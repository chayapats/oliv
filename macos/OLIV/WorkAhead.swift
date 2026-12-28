// Long dictations: what is over while the key is still held is worked on then,
// so that the wait after release is that of a short dictation, however long the
// recording is. The worker cuts it where the speaker pauses (`ahead` in
// oliv-sidecar) and keeps the text of every part for the `dictate` that follows.
// The app only sends the sound: without this the text would be the same, later.

import Foundation

/// The model does one thing at a time. A preview that had to wait for a part of
/// the text would look slow, and slow previews are turned off.
final class ModelTurn: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    /// False when the other one has it: try again a little later.
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        defer { taken = true }
        return !taken
    }

    func give() { lock.lock(); taken = false; lock.unlock() }
}

/// The work for one hold of the key: started when the mic is live, stopped at
/// release. A part that is being worked on then is finished: it is needed.
final class WorkAhead: @unchecked Sendable {
    struct Hooks {
        /// Copy the recording in progress from a sample on into the buffer (see
        /// AudioCapture.copySamples).
        var copy: (_ from: Int, _ buffer: inout [Float]) -> (copied: Int, left: Int)
        /// Blocking. How many of the samples are now done. `first`: a new
        /// recording begins.
        var work: (_ samples: [Float], _ first: Bool) throws -> Int
    }

    /// What can be heard at once, in samples: with more the first part is over
    /// (`parts` in oliv-text).
    static let longest = Int(28 * AudioCapture.targetSampleRate)

    private let hooks: Hooks
    private let turn: ModelTurn
    private let queue = DispatchQueue(label: "com.oliv.work-ahead", qos: .userInitiated)
    private let stopLock = NSLock()
    private var stopped = false
    // Confined to `queue`.
    private var timer: DispatchSourceTimer?
    private var done = 0

    init(turn: ModelTurn, hooks: Hooks) {
        self.turn = turn
        self.hooks = hooks
    }

    func start(tick: TimeInterval = 0.05) {
        queue.sync {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + tick, repeating: tick, leeway: .milliseconds(20))
            timer.setEventHandler { [weak self] in self?.look() }
            self.timer = timer
            timer.resume()
        }
    }

    /// Never waits.
    func stop() {
        stopLock.lock(); stopped = true; stopLock.unlock()
        queue.async { [self] in end() }
    }

    private var isStopped: Bool { stopLock.lock(); defer { stopLock.unlock() }; return stopped }

    private func end() {
        timer?.cancel()
        timer = nil
    }

    private func look() {
        var buffer = [Float]()
        guard !isStopped, hooks.copy(done, &buffer).left > Self.longest, turn.take() else { return }
        defer { turn.give() }
        buffer = [Float](repeating: 0, count: Self.longest + 1)
        guard hooks.copy(done, &buffer).copied == buffer.count, !isStopped else { return }
        do {
            done += try hooks.work(buffer, done == 0)
        } catch {
            // The dictation after release does all of it.
            NSLog("%@", "OLIV: work ahead stopped (\(error))")
            end()
        }
    }
}

extension SidecarClient {
    /// Work on the first part of `samples`, more than `longest`. Shares the
    /// request queue with `dictate`, which waits for a part that has begun.
    func ahead(samples: [Float], engine: String, options: DictationOptions, first: Bool) throws -> Int {
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        let body = Self.aheadBody(engine: engine, pcmB64: data.base64EncodedString(), options: options, first: first)
        let reply = try exchange(body, timeout: Self.dictateTimeout(audioSeconds: Double(WorkAhead.longest) / AudioCapture.targetSampleRate))
        return (reply["done"] as? NSNumber)?.intValue ?? 0
    }

    /// The `dictate` request with another command: the worker uses its work
    /// only for a dictation that wants the same.
    nonisolated static func aheadBody(engine: String, pcmB64: String, options: DictationOptions, first: Bool) -> [String: Any] {
        var body = dictateBody(engine: engine, pcmB64: pcmB64, cleanup: options.cleanup,
                               removeFillers: options.removeFillers, replacements: options.replacements,
                               vocabulary: options.vocabulary, formatCommands: options.formatCommands,
                               thaiFormat: options.thaiFormat, dictionary: options.dictionary,
                               screenText: options.screenText, smart: options.smart)
        body["cmd"] = "ahead"
        if first { body["first"] = true }
        return body
    }
}
