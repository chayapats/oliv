// SidecarClient (W3-T3) — the app-side half of the native STT+cleanup bridge.
//
// Wave-3 architecture: this Swift app owns all macOS integration and delegates
// BOTH heavy pipeline stages (STT + cleanup) to a Rust worker + native MLX helper
// spoken to over a line-oriented JSON stdio protocol. It retains the same
// spawn-lazily / bounded-read / kill-and-respawn-on-trouble discipline, ported
// to Foundation Process + a reader Thread + an NSCondition line queue.
//
// Protocol (implemented in rust/crates/oliv-sidecar):
//   {"cmd":"ping"}                                   -> {"ok",pid}
//   {"cmd":"warm","engine","cleanup"}                -> {"ok",t_stt_load,t_cleanup_load}
//   {"cmd":"dictate","engine","cleanup","pcm_b64"}   -> {"ok",raw,final,t_stt,t_cleanup,...}
//   {"cmd":"shutdown"} | EOF on stdin                -> exit 0
// Every request carries a monotonically increasing "id" echoed back on the
// reply; the client matches replies by id and drains stray/out-of-order lines.
// The server's stdout carries ONLY protocol JSON (fd discipline enforced
// server-side); its stderr (mlx/HF chatter) we discard.
//
// ROBUSTNESS CONTRACT (ported verbatim in spirit from app/cleanup.py)
// ------------------------------------------------------------------
// Foundation's FileHandle reads block uninterruptibly, so a wedged sidecar
// would hang the app forever. Instead a reader Thread drains stdout into a
// bounded LineQueue and every request does a bounded get. A request that times
// out / hits EOF / sees a dead process leaves the sidecar in an unknown state,
// so we KILL it and RESPAWN on the next call (self-heal); the caller gets a
// typed SidecarError and never crashes. Requests are serialized over a single
// serial queue — the sidecar is single-threaded, one request in flight.
//
// FAILURE PHILOSOPHY (who loses what)
// -----------------------------------
// A cleanup failure is NOT a client-visible failure: the server degrades to
// final==raw with cleanup_error set and still replies ok:true, exactly like
// CleanupClient's "never lose/corrupt the transcript" guarantee — so dictate()
// returns success with cleanupError populated. Only comms failure (spawn /
// timeout / dead pipe / bad JSON) or an STT failure (ok:false) throws; on the
// Swift side the raw transcript lives inside the sidecar, so there is nothing
// to fall back to here — the caller drops the utterance (log, return to idle).

import Foundation

/// What `warm` reports back (model load times, seconds).
struct WarmResult {
    let tSTTLoad: Double
    let tCleanupLoad: Double
    /// True when the sidecar took the async background-cleanup path (Option B):
    /// STT loaded synchronously and warm returned immediately, with Gemma still
    /// loading on a daemon thread. `tCleanupLoad` is 0.0 in that case (the load is
    /// not timed into the reply). Defaults false, so an absent key — the sync path,
    /// cleanup disabled, or an older sidecar — decodes as false. Informational: the
    /// caller may ignore it (used only so the warm NSLog isn't a misleading 0.0s).
    var cleanupWarming: Bool = false
}

/// Every SidecarClient failure surfaces as one of these so the caller can turn
/// it into "drop utterance gracefully" without crashing. Mirrors the reasons
/// CleanupClient folds into `used_fallback`.
enum SidecarError: Error, CustomStringConvertible {
    /// The child could not be spawned (native executable missing, exec failed).
    case notSpawned(String)
    /// Bounded read expired or the sidecar died mid-request → killed, will
    /// respawn on the next call.
    case timeout(String)
    /// Write to a dead pipe → killed, will respawn.
    case processDied(String)
    /// The sidecar replied ok:false (e.g. STT failed). Process stays alive.
    case replyError(String)
    /// The sidecar runs, but not the helper that holds the models, for example
    /// because a library is missing; with what macOS said about it.
    case helperCannotStart(String)

    var description: String {
        switch self {
        case let .notSpawned(m): return "sidecar not spawned: \(m)"
        case let .timeout(m): return "sidecar timeout: \(m)"
        case let .processDied(m): return "sidecar process died: \(m)"
        case let .replyError(m): return "sidecar returned an error: \(m)"
        case let .helperCannotStart(m): return "the model helper cannot start: \(m)"
        }
    }
}

/// A recording's idle reservation. Finish is safe from cancellation, teardown
/// and worker completion; only the first finish sends a release.
final class CleanupPrewarmSession {
    private let lock = NSLock()
    private var release: (() -> Void)?
    init(release: @escaping () -> Void) { self.release = release }
    func finish() {
        lock.lock()
        let action = release
        release = nil
        lock.unlock()
        action?()
    }
    deinit { finish() }
}

final class SidecarClient {
    static let defaultEngine = X1Profile.turboID

    // Bounded read budgets. warm is LONG (it loads both models, which is slow
    // from a cold disk); dictate is the per-utterance ceiling; ping is a fast
    // liveness probe.
    static let warmTimeout: TimeInterval = 120.0
    static let dictateTimeout: TimeInterval = 45.0
    /// The ceiling for one utterance of `audioSeconds`: `dictateTimeout` up
    /// to 20 s of audio, then growing with the recording (which may be 10
    /// minutes long). It stays above the worker's own limits, `stt_timeout` and
    /// `patience` in oliv-sidecar together for every part it cuts the recording
    /// into: a worker that is killed while it works loses what was said.
    static func dictateTimeout(audioSeconds: Double) -> TimeInterval {
        dictateTimeout + 6.5 * max(0, audioSeconds - 20)
    }
    static let pingTimeout: TimeInterval = 5.0

    private let command: [String]     // [executable, args...]
    // Extra environment for the child, merged over the inherited env (nil =
    // inherit only): where the model helper is.
    private let environment: [String: String]?
    let engine: String

    // All of these are touched ONLY on `requestQueue` (spawn / forceKill /
    // writeLine / readReply run inside a queued transaction), so no lock is
    // needed beyond the queue itself.
    // userInitiated: the user is holding the key waiting on their transcript.
    // Matching QoS on the reader Thread keeps the request→reply chain free of
    // priority inversions.
    private let requestQueue = DispatchQueue(label: "com.oliv.sidecar.requests", qos: .userInitiated)
    private let memoryPolicyLock = NSLock()
    private let cleanupPrewarmQueue = DispatchQueue(label: "com.oliv.sidecar.cleanup-prewarm", qos: .utility)
    private var cleanupIdleSeconds: Int?
    private var proc: Process?
    /// Set and cleared on `requestQueue`; every write also holds `stdinLock`, so
    /// `sendOutOfBand` can write a short line while a request is in flight
    /// without interleaving with it.
    private var stdinHandle: FileHandle?
    private let stdinLock = NSLock()
    private let outOfBandQueue = DispatchQueue(label: "com.oliv.sidecar.out-of-band", qos: .userInitiated)
    private var stdoutPipe: Pipe?
    // Fresh per spawn so a respawn can never read a dead child's leftover lines
    // (the CleanupClient "fresh queue per process" rule).
    private var lineQueue = LineQueue()
    private var reqID = 0
    /// The last `readReply` came to nothing because the worker went away, not
    /// because it took too long.
    private var workerEnded = false

    // Which model files the worker reads (`ModelFolders.workerEnvironment`),
    // over `environment`. Touched only on requestQueue.
    private var modelEnvironment: [String: String]
    /// The same as last asked for, so that asking again never waits for the
    /// request that is running. Under `memoryPolicyLock`.
    private var wantedModelEnvironment: [String: String]

    /// Told why the programs that run the model do not start on this Mac, and
    /// nil once they do. Called on a background queue, and only on a change.
    var onCannotStart: ((String?) -> Void)?
    private var cannotStart: String?   // touched only on requestQueue

    private func note(cannotStart reason: String?) {
        guard reason != cannotStart else { return }
        cannotStart = reason
        onCannotStart?(reason)
    }

    // MARK: Init / root resolution

    /// Designated init — spawns `command[0]` with the rest as arguments, with
    /// `environment` merged over the inherited env. Tests point this at a
    /// scripted fake child; production uses the convenience init.
    init(
        command: [String],
        environment: [String: String]? = nil,
        modelEnvironment: [String: String] = [:],
        engine: String = SidecarClient.defaultEngine
    ) {
        self.command = command
        self.environment = environment
        self.modelEnvironment = modelEnvironment
        wantedModelEnvironment = modelEnvironment
        self.engine = engine
    }

    /// Dev/prod init: resolves the bundled runtime if the .app ships one, else
    /// locally built native workers (see `resolveLaunch()`). This is what the app and the
    /// `--e2e-file` harness construct.
    convenience init(tier: PolisherTier = .x1) {
        let launch = SidecarClient.resolveLaunch()
        self.init(command: launch.command, environment: launch.environment,
                  modelEnvironment: X1Profile.folders.workerEnvironment(tier))
    }

    /// How a production sidecar is launched: the native worker command, where
    /// the model helper is, and whether they came from the app bundle (or a
    /// source checkout).
    struct Launch {
        let command: [String]               // [oliv-sidecar]
        let environment: [String: String]   // merged over the inherited env
        let bundled: Bool
    }

    /// Resolve the Rust worker and the model helper it starts. Which models
    /// they read is not decided here: see `ModelFolders`. A missing native
    /// build fails explicitly instead of falling back to a Python interpreter.
    static func resolveLaunch() -> Launch {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("oliv-runtime/bin")
        if let bin = bundled, FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent("oliv-sidecar").path) {
            return launch(bin: bin, tokenizer: bin.appendingPathComponent("whisper-tokenizer"), bundled: true)
        }
        let root = devRoot()
        return launch(bin: root.appendingPathComponent("build/native-runtime"),
                      tokenizer: root.appendingPathComponent("macos/OLIVInference/Resources/whisper-tokenizer"),
                      bundled: false)
    }

    private static func launch(bin: URL, tokenizer: URL, bundled: Bool) -> Launch {
        Launch(command: [bin.appendingPathComponent("oliv-sidecar").path],
               environment: ["OLIV_INFERENCE_EXECUTABLE": bin.appendingPathComponent("oliv-inference").path,
                             "OLIV_WHISPER_TOKENIZER": tokenizer.path],
               bundled: bundled)
    }

    /// The source checkout of a DEV build, whose workers are not in the bundle:
    /// OLIV_DEV_ROOT, else where this file was compiled. Only a debug build
    /// knows the latter: a release must not carry the paths of the Mac it was
    /// built on.
    private static func devRoot() -> URL {
        if let root = ProcessInfo.processInfo.environment["OLIV_DEV_ROOT"], !root.isEmpty {
            return URL(fileURLWithPath: root)
        }
        #if DEBUG
        return URL(fileURLWithPath: #filePath)   // <root>/macos/OLIV/SidecarClient.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #else
        return Bundle.main.bundleURL
        #endif
    }

    deinit {
        // Never orphan the child (also the app-quit guard: even if this never
        // runs, the sidecar exits on stdin EOF when our end of the pipe closes).
        requestQueue.sync { self.forceKill() }
    }

    // MARK: Public API

    /// Persist the desired policy across worker respawns. Updating Settings
    /// never waits on a model load or interrupts an in-flight dictation.
    func setCleanupIdleSeconds(_ seconds: Int) {
        precondition(seconds == 0 || seconds == 30)
        memoryPolicyLock.lock()
        let changed = cleanupIdleSeconds != seconds
        cleanupIdleSeconds = seconds
        memoryPolicyLock.unlock()
        guard changed else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            do {
                _ = try self.exchange(["cmd": "memory_policy"], timeout: Self.warmTimeout)
                self.memoryPolicyLock.lock()
                let keepReady = self.cleanupIdleSeconds == 0
                self.memoryPolicyLock.unlock()
                if keepReady { try self.prewarmCleanup() }
            } catch { /* The next request reapplies the policy and loads lazily. */ }
        }
    }

    /// Load cleanup weights while the microphone is recording. The helper
    /// acknowledges immediately and shares any in-flight model load.
    func prewarmCleanup(recordingToken: String? = nil) throws {
        var body: [String: Any] = ["cmd": "cleanup_warm"]
        if let recordingToken { body["recording_token"] = recordingToken }
        _ = try exchange(body, timeout: SidecarClient.warmTimeout)
    }

    /// Begin and end share a serial queue, even for an immediately cancelled
    /// press. An old recording's release cannot clear a later recording's token.
    func beginCleanupPrewarm() -> CleanupPrewarmSession {
        let token = UUID().uuidString
        cleanupPrewarmQueue.async { [self] in try? prewarmCleanup(recordingToken: token) }
        return CleanupPrewarmSession { [weak self] in
            self?.cleanupPrewarmQueue.async { [weak self] in
                _ = try? self?.exchange(["cmd": "cleanup_release", "recording_token": token], timeout: Self.warmTimeout)
            }
        }
    }

    /// Front-load both stages so the first real dictate is warm. LONG timeout.
    /// Throws on any comms failure (non-fatal to the caller — cleanup/STT just
    /// load lazily on the first dictate instead).
    @discardableResult
    func warm(engine: String? = nil, cleanup: Bool,
              backgroundCleanup: Bool = false) throws -> WarmResult {
        var body: [String: Any] = [
            "cmd": "warm",
            "engine": engine ?? self.engine,
            "cleanup": cleanup,
        ]
        // Omit-when-default (like thai_format / remove_fillers / vocabulary): the
        // key is absent unless the caller opts in, so a default warm is byte-
        // identical on the wire to the pre-Option-B request (eval / CLI / OLIVMain
        // stay fully synchronous). Option B: the launch warm (DictationController)
        // passes true so warm returns after STT while Gemma loads in the background.
        if backgroundCleanup { body["background_cleanup"] = true }
        let reply = try exchange(body, timeout: SidecarClient.warmTimeout)
        return WarmResult(
            tSTTLoad: SidecarClient.double(reply["t_stt_load"]),
            tCleanupLoad: SidecarClient.double(reply["t_cleanup_load"]),
            cleanupWarming: (reply["cleanup_warming"] as? Bool) ?? false
        )
    }

    /// Transcribe (+optionally clean) one utterance. `samples` are the little-
    /// endian Float32 mono 16 kHz array AudioCapture produces — base64-encoded
    /// straight into pcm_b64 (exactly what the sidecar decodes with
    /// np.frombuffer(dtype=float32)). Throws only on comms failure or STT
    /// failure; a cleanup failure comes back as success with cleanupError set.
    ///
    /// W4-T1: `removeFillers` (default OFF — the app passes the Settings value,
    /// which defaults ON) strips filler words before cleanup; `replacements`
    /// (default empty — OMITTED from the request when empty, keeping the wire
    /// backward-compatible) is the user's spoken→replacement snippet table
    /// applied as a final boundary-guarded pass.
    ///
    /// B3 `vocabulary` (default empty — omitted when empty) is a term list the
    /// sidecar joins into a Whisper initial_prompt to bias the decode toward
    /// those words/spellings. B4 `formatCommands` (default OFF) turns on the
    /// spoken formatting-command pass (new line / paragraph / bullet). Both are
    /// omitted-when-default so a defaults dictate stays byte-identical on the wire.
    ///
    /// `dictionary` (omitted when empty): the personal Dictionary's enabled
    /// entries as `{word, correction?, starred}`, applied by the Rust pipeline
    /// exactly as the OLIV server applies its copy.
    func dictate(samples: [Float], engine: String? = nil, cleanup: Bool,
                 removeFillers: Bool = false,
                 replacements: [String: String] = [:],
                 vocabulary: [String] = [],
                 formatCommands: Bool = false,
                 thaiFormat: Bool = false,
                 dictionary: [DictionaryEntry] = [],
                 screenText: [String] = [],
                 smart: Bool = false) throws -> DictationResult {
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        let body = Self.dictateBody(
            engine: engine ?? self.engine, pcmB64: data.base64EncodedString(),
            cleanup: cleanup, removeFillers: removeFillers,
            replacements: replacements, vocabulary: vocabulary,
            formatCommands: formatCommands, thaiFormat: thaiFormat,
            dictionary: dictionary, screenText: screenText, smart: smart)
        let reply = try exchange(body, timeout: SidecarClient.dictateTimeout(
            audioSeconds: Double(samples.count) / 16_000))
        return DictationResult(
            raw: reply["raw"] as? String ?? "",
            final: reply["final"] as? String ?? "",
            tSTT: SidecarClient.double(reply["t_stt"]),
            tCleanup: SidecarClient.double(reply["t_cleanup"]),
            llmRan: reply["llm_ran"] as? Bool ?? false,
            gateReason: reply["gate_reason"] as? String ?? "",
            guardrailFlag: reply["guardrail_flag"] as? String ?? "",
            cleanupError: reply["cleanup_error"] as? String,
            fillersRemoved: (reply["fillers_removed"] as? NSNumber)?.intValue ?? 0,
            replacementsFired: (reply["replacements_fired"] as? NSNumber)?.intValue ?? 0,
            formatCommandsFired: (reply["format_commands_fired"] as? NSNumber)?.intValue ?? 0,
            thaiFormatFired: (reply["thai_format_fired"] as? NSNumber)?.intValue ?? 0,
            noSpeech: reply["no_speech"] as? Bool ?? false,
            sttRedecoded: reply["stt_redecoded"] as? Bool ?? false
        )
    }

    /// Read other model files (another size of OLIV X1). A change shuts down
    /// the running worker and model helper, which gives the old model's memory
    /// back; the next request starts them with the new files. Never waits:
    /// every change of a setting comes through here, on the main thread.
    @discardableResult
    func setModelEnvironment(_ next: [String: String]) -> Bool {
        memoryPolicyLock.lock()
        let changed = next != wantedModelEnvironment
        wantedModelEnvironment = next
        memoryPolicyLock.unlock()
        guard changed else { return false }
        requestQueue.async { [weak self] in
            self?.modelEnvironment = next
            self?.shutDown()
        }
        return true
    }

    /// Fast liveness probe. Returns the sidecar's pid.
    @discardableResult
    func ping(timeout: TimeInterval = SidecarClient.pingTimeout) throws -> Int {
        let reply = try exchange(["cmd": "ping"], timeout: timeout)
        return (reply["pid"] as? NSNumber)?.intValue ?? -1
    }

    /// Shut the sidecar down cleanly: send shutdown, close our stdin (belt-and-
    /// suspenders EOF), wait briefly, then force-terminate. Idempotent; leaves
    /// no orphan. Mirrors CleanupClient.close().
    func close() { requestQueue.sync { shutDown() } }

    /// On requestQueue.
    private func shutDown() {
        guard let proc = self.proc else { return }
        if proc.isRunning {
            // Best-effort graceful shutdown; ignore a broken pipe.
            try? self.writeLine(["cmd": "shutdown"])
            try? self.stdinHandle?.close()
        }
        if SidecarClient.waitForExit(proc, timeout: 5.0) {
            self.dropProcess()   // graceful exit — just release handles.
        } else {
            self.forceKill()     // still up after 5s — terminate/kill.
        }
    }

    /// Immediate, NON-BLOCKING teardown for app termination. Unlike `close()`,
    /// this never touches `requestQueue`, so quitting can never be frozen behind
    /// an in-flight request. A `warm` holds the serial `requestQueue` for the
    /// ENTIRE (cold) model load — tens of seconds — and `close()`'s
    /// `requestQueue.sync` on the main thread would block there the whole time,
    /// which macOS shows as "OLIV is not responding" and a quit that appears to
    /// hang. Here we SIGKILL the child directly and close our stdin; the child
    /// would also EOF-exit once the pipe closes, so this just reaps it at once.
    /// Reading `proc` off the queue is a deliberate, benign race — ARC keeps the
    /// Process alive across the access, and kill() on an already-dead pid is a
    /// harmless no-op (ESRCH). Use ONLY on the terminate path.
    func terminateNow() {
        if let pid = proc?.processIdentifier, pid > 0 {
            kill(pid, SIGKILL)
        }
        try? stdinHandle?.close()
    }

    // MARK: Serialized request/reply transaction

    /// Drive one request→reply on the serial queue. Ported from
    /// CleanupClient.clean/warm_up's shared body. INTERNAL so tests can exercise
    /// the raw protocol (garbage/timeout/stray-line paths) via a fake child.
    @discardableResult
    func exchange(_ body: [String: Any], timeout: TimeInterval) throws -> [String: Any] {
        try requestQueue.sync {
            guard ensureSpawned() else {
                note(cannotStart: "the worker cannot be launched")
                throw SidecarError.notSpawned("could not launch \(command.first ?? "?")")
            }
            reqID += 1
            let rid = reqID
            // The one request that cannot succeed when the programs don't run.
            let warms = body["cmd"] as? String == "warm"
            var payload = body
            memoryPolicyLock.lock()
            if let cleanupIdleSeconds { payload["cleanup_idle_seconds"] = cleanupIdleSeconds }
            memoryPolicyLock.unlock()
            payload["id"] = rid
            lineQueue.drain()            // discard stale lines before this request
            do {
                try writeLine(payload)
            } catch {
                forceKill()              // dead pipe → respawn next call
                if warms { note(cannotStart: "the worker ended at once") }
                throw SidecarError.processDied("write failed: \(error)")
            }
            guard let reply = readReply(id: rid, timeout: timeout) else {
                // Timeout or EOF: sidecar is in an unknown state → kill, respawn
                // on the next call (the CleanupClient self-heal rule).
                forceKill()
                if warms, workerEnded { note(cannotStart: "the worker ended while the model was loading") }
                let cmd = body["cmd"] as? String ?? "?"
                throw SidecarError.timeout("'\(cmd)' timed out or sidecar died (>\(timeout)s)")
            }
            if let ok = reply["ok"] as? Bool, ok == false {
                // The sidecar rejected THIS request (bad cmd / STT failure) but
                // is still alive and serving — do NOT kill it.
                let msg = reply["error"] as? String ?? "sidecar returned ok:false"
                if reply["code"] as? String == "helperCannotStart" {
                    let reason = reply["reason"] as? String ?? msg
                    note(cannotStart: reason)
                    throw SidecarError.helperCannotStart(reason)
                }
                throw SidecarError.replyError(msg)
            }
            if warms { note(cannotStart: nil) }
            return reply
        }
    }

    // MARK: Lifecycle (all called on requestQueue)

    private var isAlive: Bool { proc != nil && (proc?.isRunning ?? false) }

    private func ensureSpawned() -> Bool {
        if isAlive { return true }
        if proc != nil { forceKill() }   // reap a dead handle before respawning
        return spawn()
    }

    private func spawn() -> Bool {
        guard let exe = command.first else { return false }
        guard FileManager.default.isExecutableFile(atPath: exe)
            || FileManager.default.fileExists(atPath: exe) else {
            NSLog("%@", "OLIV SidecarClient: executable not found: \(exe)")
            return false
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = Array(command.dropFirst())
        // With nothing of ours to add, the child inherits unchanged.
        if environment != nil || !modelEnvironment.isEmpty {
            proc.environment = ProcessInfo.processInfo.environment
                .merging(environment ?? [:]) { $1 }
                .merging(modelEnvironment) { $1 }
        }
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        // The sidecar re-points fd 1 at stderr, so its stderr carries only
        // chatter/tracebacks — discard it (a diagnostic log file is W3-T4).
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            NSLog("%@", "OLIV SidecarClient: spawn failed for \(exe): \(error)")
            return false
        }

        self.proc = proc
        // A write to a sidecar that just died must fail, not SIGPIPE the app.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdinLock.lock()
        self.stdinHandle = stdinPipe.fileHandleForWriting
        stdinLock.unlock()
        self.stdoutPipe = stdoutPipe
        // Fresh queue for this process; capture it + the handle by value so the
        // reader never touches self (no data race with the request queue).
        let queue = LineQueue()
        self.lineQueue = queue
        let readHandle = stdoutPipe.fileHandleForReading
        let reader = Thread { SidecarClient.readerLoop(readHandle, into: queue) }
        reader.name = "oliv-sidecar-reader"
        reader.qualityOfService = .userInitiated
        reader.start()
        return true
    }

    /// Terminate (bounded), release handles. Leaves self.proc == nil. Port of
    /// CleanupClient._kill.
    private func forceKill() {
        guard let proc = self.proc else { return }
        if proc.isRunning {
            proc.terminate()   // SIGTERM
            if !SidecarClient.waitForExit(proc, timeout: 2.0) {
                kill(proc.processIdentifier, SIGKILL)
                _ = SidecarClient.waitForExit(proc, timeout: 2.0)
            }
        }
        dropProcess()
    }

    /// Release process handles without signalling (the child already exited).
    private func dropProcess() {
        stdinLock.lock()
        try? stdinHandle?.close()   // signals EOF to a still-graceful child
        stdinHandle = nil
        stdinLock.unlock()
        // The reader Thread owns the stdout read handle; it ends on EOF when the
        // child dies and releases the fd. Dropping our Pipe ref here is enough.
        stdoutPipe = nil
        proc = nil
    }

    // MARK: I/O primitives (on requestQueue, except the reader)

    private func writeLine(_ obj: [String: Any]) throws {
        let data = try SidecarClient.encode(obj)
        stdinLock.lock(); defer { stdinLock.unlock() }
        guard let handle = stdinHandle else {
            throw SidecarError.processDied("no stdin handle")
        }
        try handle.write(contentsOf: data)
    }

    /// Write one request that the sidecar acts on at once and never answers
    /// (`cancel_preview`), even while another request holds `requestQueue`.
    /// Never blocks the caller; dropped when no sidecar is running.
    func sendOutOfBand(_ obj: [String: Any]) {
        guard let data = try? SidecarClient.encode(obj) else { return }
        outOfBandQueue.async { [weak self] in
            guard let self else { return }
            self.stdinLock.lock(); defer { self.stdinLock.unlock() }
            try? self.stdinHandle?.write(contentsOf: data)
        }
    }

    /// Read lines until one parses as JSON with the matching id, or
    /// timeout/EOF. Skips blank / non-JSON / stray-id lines (tolerate
    /// out-of-order & garbage). Port of CleanupClient._read_reply.
    private func readReply(id: Int, timeout: TimeInterval) -> [String: Any]? {
        workerEnded = false
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return nil }
            guard let item = lineQueue.get(timeout: remaining) else {
                return nil   // timed out
            }
            guard case let .line(text) = item else {
                workerEnded = true
                return nil   // EOF sentinel: the sidecar exited
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let obj = SidecarClient.decode(trimmed) else {
                // Non-JSON on the protocol channel — skip and keep reading, same
                // as CleanupClient (logs debug, drains until the real reply).
                continue
            }
            // Stray/foreign id under the lock is unexpected; skip it.
            guard (obj["id"] as? NSNumber)?.intValue == id else { continue }
            return obj
        }
    }

    // MARK: Static helpers (pure)

    /// Blocking reader: split the sidecar's stdout into newline-delimited lines
    /// and push each into `queue`, then an EOF sentinel. Runs on its own Thread
    /// so a wedged sidecar blocks HERE, never the request queue — the Swift
    /// equivalent of CleanupClient's daemon reader thread.
    private static func readerLoop(_ handle: FileHandle, into queue: LineQueue) {
        var buffer = [UInt8]()
        while true {
            let chunk = handle.availableData   // blocks; empty Data == EOF
            if chunk.isEmpty { break }
            buffer.append(contentsOf: chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineBytes = Array(buffer[..<nl])
                buffer.removeSubrange(...nl)
                if let s = String(bytes: lineBytes, encoding: .utf8) {
                    queue.put(.line(s))
                }
            }
        }
        if !buffer.isEmpty, let s = String(bytes: buffer, encoding: .utf8) {
            queue.put(.line(s))
        }
        queue.put(.eof)
    }

    private static func encode(_ obj: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: obj, options: [])
        data.append(0x0A)   // newline framing
        return data
    }

    private static func decode(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }

    /// JSON numbers arrive as NSNumber whether the source was int or float;
    /// bridge both to Double.
    private static func double(_ value: Any?) -> Double {
        (value as? NSNumber)?.doubleValue ?? 0
    }

    /// Bounded wait for a child to exit (polling — Foundation reaps the zombie
    /// via its own proc dispatch source, so isRunning flips cleanly). Returns
    /// true if it exited within `timeout`.
    private static func waitForExit(_ proc: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            usleep(20_000)   // 20 ms
        }
        return !proc.isRunning
    }

    // MARK: Test seams

    #if DEBUG
    /// Test-only: is the child process currently running? Read on the request
    /// queue so it never races spawn/forceKill.
    var _isAliveForTests: Bool { requestQueue.sync { isAlive } }
    /// Test-only: the current child's pid, or nil if none.
    var _pidForTests: Int32? { requestQueue.sync { proc?.processIdentifier } }
    #endif
}

/// Thread-safe FIFO of stdout lines with a bounded (deadline) get — the
/// NSCondition analogue of CleanupClient's queue.Queue. `.eof` marks the pipe
/// closing (worker exited).
private final class LineQueue {
    enum Item {
        case line(String)
        case eof
    }

    private let cond = NSCondition()
    private var items: [Item] = []

    func put(_ item: Item) {
        cond.lock()
        items.append(item)
        cond.signal()
        cond.unlock()
    }

    /// Discard buffered lines before a new request (CleanupClient._drain_queue).
    func drain() {
        cond.lock()
        items.removeAll()
        cond.unlock()
    }

    /// Bounded get: returns the next item, or nil if `timeout` elapses first.
    func get(timeout: TimeInterval) -> Item? {
        cond.lock()
        defer { cond.unlock() }
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while items.isEmpty {
            if !cond.wait(until: deadline) { return nil }   // timed out
        }
        return items.removeFirst()
    }
}

// MARK: Request body

extension SidecarClient {
    /// Enabled entries in the sidecar's `dictionary` wire shape.
    nonisolated static func dictionaryWireEntries(_ entries: [DictionaryEntry]) -> [[String: Any]] {
        entries.filter(\.enabled).map { entry in
            var obj: [String: Any] = ["word": entry.word, "starred": entry.starred]
            if let correction = entry.correction { obj["correction"] = correction }
            return obj
        }
    }

    /// Pure request-body builder for `dictate` (test seam): the omit-when-
    /// default idiom lives here, so hermetic tests can assert the exact wire
    /// shape (including the `dictionary` passthrough) without a sidecar.
    nonisolated static func dictateBody(engine: String, pcmB64: String, cleanup: Bool,
                                        removeFillers: Bool = false,
                                        replacements: [String: String] = [:],
                                        vocabulary: [String] = [],
                                        formatCommands: Bool = false,
                                        thaiFormat: Bool = false,
                                        dictionary: [DictionaryEntry] = [],
                                        screenText: [String] = [],
                                        smart: Bool = false) -> [String: Any] {
        var body: [String: Any] = [
            "cmd": "dictate",
            "engine": engine,
            "cleanup": cleanup,
            "pcm_b64": pcmB64,
        ]
        // Protocol default is false/absent; send the flag only when on, and the
        // table only when non-empty, so a defaults-off dictate is byte-identical
        // on the wire to the pre-W4-T1 request.
        if removeFillers { body["remove_fillers"] = true }
        if !replacements.isEmpty { body["replacements"] = replacements }
        if !vocabulary.isEmpty { body["vocabulary"] = vocabulary }
        if formatCommands { body["format_commands"] = true }
        if thaiFormat { body["thai_format"] = true }
        let wire = dictionaryWireEntries(dictionary)
        if !wire.isEmpty { body["dictionary"] = wire }
        // Names on screen, only with cleanup (the matcher runs inside it).
        if cleanup, !screenText.isEmpty { body["screen_text"] = screenText }
        // Smart mode works on the cleanup's result; without cleanup there is none.
        if cleanup, smart { body["smart"] = true }
        return body
    }
}
