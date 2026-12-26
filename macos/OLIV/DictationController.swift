// Dictation coordinator — wires HotkeyMonitor + AudioCapture + TextInjector
// into the press/record/release/paste loop and drives AppState (W3-T2).
//
// This is the Swift analogue of app/audio.py's DictationSession + the
// app/dictation.py DictationApp failure philosophy: any stage failing must
// NEVER crash the app or lose text — log and return to idle. The heavy work
// (open → bounded stop → transcribe → paste) runs OFF the main thread so the hotkey
// tap thread and the UI are never blocked; only AppState transitions touch the
// main actor.
//
//   press   → idle → recording, AudioCapture.start()
//   release → recording → processing, then on a worker:
//               samples = AudioCapture.stop()   (bounded)
//               text    = await transcriber(samples)  (W3-T3 sidecar; nil = no-op)
//               TextInjector.inject(text)
//             → idle
//
// The `transcriber` hook defaults to nil so W3-T2 is complete and testable
// without STT; the native sidecar supplies STT and cleanup.

import AppKit
import Foundation

@MainActor
final class DictationController {
    private let appState: AppState
    private let audio: AudioCapture
    private let captureWorker: CaptureWorker
    private var captureRequest: CaptureStartRequest?
    /// Request currently draining its post-release tail in `captureWorker.stop`;
    /// kept so `stop(immediate:)` cancels it immediately without waiting.
    private var stoppingRequest: CaptureStartRequest?
    private var processingTask: Task<Void, Never>?
    private let injector: TextInjector
    private var hotkey: HotkeyMonitor?
    /// Separate tap for "undo last dictation" (momentary press → Cmd+Z). Nil
    /// when the undo binding is cleared or overlaps a push-to-talk chord.
    private var undoHotkey: HotkeyMonitor?
    /// Text from the most recent successful auto-paste. Cleared after a
    /// successful undo, or replaced by the next pastedOK. clipboard-only /
    /// fallback pastes do not count — Cmd+Z would not reverse them.
    private var lastPastedText: String?

    /// Auto-learn undo→redictate tracking (proposal-only, no silent learning).
    /// Set when an undo fires; consumed one-shot by `noteUndoThenRedictate`
    /// when the next paste lands within `autoLearnWindowSeconds`. Wired to the
    /// store by the coordinator; nil = auto-learn disabled.
    weak var autoLearnSettings: OLIVSettings?
    var lastUndoneForLearn: (text: String, at: Date)?
    var autoLearnWindowSeconds: Double = 30

    /// samples → transcript. nil / no-op until W3-T3 wires the sidecar in. Kept
    /// as a fallback seam (tests / future backends); when `sidecar` is set it
    /// takes precedence in the release path.
    var transcriber: (([Float]) async -> String?)?

    /// W3-T3: the STT + cleanup sidecar. When set, `release` transcribes+cleans
    /// via it and pastes `final`. nil = the controller is STT-less (W3-T2 mode).
    var sidecar: SidecarClient?
    private var cleanupPrewarm: CleanupPrewarmSession?
    /// Model-free capture tests can observe reservation lifetime.
    var cleanupPrewarmer: (() -> CleanupPrewarmSession)?

    /// STT engine id handed to the sidecar (its DEFAULT_ENGINE).
    var sttEngine: String = SidecarClient.defaultEngine
    var olivAPIConfiguration: OLIVAPIConfiguration?
    var server: ServerLink = .shared
    /// What could not become text yet, for `retryKept()`.
    var kept: KeptRecordings = .shared
    /// The whole model is on this Mac.
    var thisMacReady: () -> Bool = { MainActor.assumeIsolated { ModelStore.shared.isReady } }
    /// Test seam: what the pill told the user.
    var noticeObserver: ((String) -> Void)?
    private var recordingEngine: String?

    /// Cleanup global on/off (menu/Settings default on). The Wave-2 per-app
    /// override lives in `verbatimApps`; `resolveCleanup` folds the two together
    /// at release-time (W3-T4).
    var cleanupEnabled: Bool = true

    /// W4-T1 Feature B: strip filler words before cleanup (Settings default ON).
    /// Sent per-dictate.
    var removeFillers: Bool = true

    /// Smart mode (`OLIVSettings.smartMode`, default OFF, no Settings control
    /// yet): local dictations with cleanup lose what the speaker took back.
    var smartMode: Bool = false

    /// B4 formatting-command toggle (default OFF), live-applied from Settings.
    var formatCommands: Bool = false

    /// The personal Dictionary (live-applied from Settings). Local engines get
    /// it per dictate; the OLIV API applies its own synced copy.
    var dictionaryEntries: [DictionaryEntry] = []
    /// 0.2.0 replacements kept outside the Dictionary (OLIVSettings.legacySnippets).
    var legacySnippets: [String: String] = [:]
    /// Whether the server applies the dictionary itself, and where to report
    /// the revision a dictation used. Wired by the coordinator.
    weak var dictionarySync: DictionarySync?

    /// Names on screen (Settings, default OFF): read the focused window at
    /// press so this dictation spells the names in it. See ScreenContext.
    var screenNames: Bool = false
    /// This press's capture, taken (or dropped) at release.
    var screenCapture: ScreenContextCapture?

    /// Thai formatting post-pass (Settings default ON): collapse repeated words
    /// to ๆ and write spoken numbers from ten up as digits. Sent per-dictate,
    /// but only when cleanup is EFFECTIVE for this utterance — verbatim apps and
    /// cleanup-off dictation skip it (D3: "verbatim = exactly what I said").
    var thaiFormat: Bool = true

    /// W3-T4 per-app verbatim list — lowercased bundle ids the user wants left
    /// VERBATIM (cleanup bypassed). This is the simplified Swift model of
    /// Wave-2's `[cleanup_apps]` on/off table: since the global switch already
    /// carries "on", the only per-app signal worth storing is "off", so the
    /// table collapses to a membership Set ("verbatim in these apps"). See
    /// `resolveCleanup` for the ported precedence.
    var verbatimApps: Set<String> = []

    /// Which push-to-talk chords the tap listens for (primary, optional
    /// secondary). Change live via `applyHotkeys(_:)` (Settings › General); a
    /// bare set only takes effect at the next `start()`.
    var hotkeyChords: [HotkeyChord] = [.default]

    /// Momentary binding that undoes the last successful paste (Cmd+Z). Nil
    /// disables the undo tap. Change live via `applyUndoHotkey(_:)`.
    var undoHotkeyChord: HotkeyChord?

    /// Command mode (#23) and translation (#24); see VoiceEditing.swift.
    /// Change live via `applyVoiceEdit(_:)`.
    var voiceEdit = VoiceEditConfiguration()
    /// Rewrites for voice editing; nil uses the sidecar.
    var transformer: TextTransforming?
    var selectionReader = SelectionReader()
    /// Voice editing runs on the on-device cleanup model, whatever the engine.
    var cleanupModelReady: () -> Bool = { X1Profile.folders.hasPolisher(.x1) }
    private var commandHotkey: HotkeyMonitor?
    private var translateHotkey: HotkeyMonitor?
    /// What the press being recorded does, frozen at press.
    private(set) var recordingMode: DictationMode = .dictate
    /// The shortcut that started the recording: only its release ends it.
    private var recordingShortcut: HoldShortcut = .pushToTalk
    /// What the hold-to-talk taps were last built for (nil before start()).
    private(set) var installedBindings: ShortcutBindings?
    /// Starts a built tap. Tests replace it so no real event tap is created.
    var startTap: (HotkeyMonitor) throws -> Void = { try $0.start() }

    /// Primary chord's first key — back-compat for tests/callers.
    var hotkeyKey: HotkeyKey {
        get { hotkeyChords[0].keys[0] }
        set { hotkeyChords = [HotkeyChord(key: newValue)] + hotkeyChords.dropFirst() }
    }
    var hotkeyKeys: [HotkeyKey] {
        get { hotkeyChords.map { $0.keys[0] } }
        set { hotkeyChords = newValue.map { HotkeyChord(key: $0) } }
    }
    /// W4-T2 Feature A: the floating recording HUD (pill). Injected by the
    /// coordinator; nil in headless/e2e and hermetic tests. Show/hide is driven
    /// purely by the status transitions below, so the pill mirrors the state
    /// machine exactly and never lingers.
    var hud: RecordingHUDController?

    /// Asked at each press: a notice when dictation can't work yet (no model, no
    /// microphone), so the user learns it before speaking and not after. nil,
    /// or no hook, lets the press through.
    var pressBlocked: (() -> HUDNotice?)?

    /// "Show recording indicator" (Settings › General, default ON). When off the
    /// HUD is never shown; live-applied via the coordinator.
    var showHUD: Bool = true

    /// Live preview (#26, Settings › General): the words so far in the HUD while
    /// the key is held. Read at each press; on-device engines only. Never pasted.
    var livePreview: Bool = false
    /// Paces previews to this Mac for the whole app run (see LivePreview.swift).
    let previewPacer = LivePreviewPacer()
    private var previewSession: LivePreviewSession?
    /// What is over of a long dictation is worked on while the key is held.
    private var workAhead: WorkAhead?
    private let modelTurn = ModelTurn()
    /// Test seam: who does that work (default: the sidecar).
    var aheadWorker: ((_ samples: [Float], _ options: DictationOptions, _ first: Bool) throws -> Int)?
    /// Test seams: how a preview is transcribed and cancelled (default: the
    /// sidecar), and what the HUD was shown.
    var previewTranscriber: ((_ samples: [Float], _ engine: String, _ seq: Int) throws -> LivePreviewResult)?
    var previewCanceller: ((_ through: Int) -> Void)?
    var previewObserver: ((String) -> Void)?

    /// The mic to dictate from (a `MicSelection` sentinel or a device UID).
    /// Snapshotted onto the capture worker, which re-resolves it on every press — so
    /// switching or unplugging a mic between dictations just works.
    var micDevice: String = MicSelection.builtIn

    /// 0.1.10 speaker-bleed pair (Settings › General, both default ON): cancel
    /// the echo of what the Mac is playing, and lower it while the key is held.
    /// Snapshotted at press — AudioCapture reads them when it opens the
    /// mic, so a flip takes effect on the next press and never mid-utterance.
    private var retryVoiceProcessing = false
    var echoCancellation: Bool = true {
        didSet { if echoCancellation != oldValue { retryVoiceProcessing = true } }
    }
    var duckOtherAudio: Bool = true

    /// 0.1.5: record pasted transcripts into AppState's in-memory history
    /// (Settings › General, default ON). Seeded + live-applied like every other
    /// knob; read at release time so mid-utterance flips can't half-apply.
    var historyEnabled: Bool = true

    /// Frontmost app's bundle id at utterance release — the app the user
    /// actually dictated into. Ported deliberately from app/dictation.py: the
    /// app resolves this ONCE, at release, NOT at paste time (the release-app's
    /// policy applies, not whatever has focus a few hundred ms later). A test
    /// seam: overridable so the resolution logic runs hermetically with a fake
    /// frontmost, no AppKit / permissions. Never throws (nil == unknown app).
    var frontmostBundleID: () -> String? = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    private var didWarmSidecar = false
    private var quitObserver: NSObjectProtocol?

    /// Bumped on every press so a `awaitDeviceLive` poll from an earlier press
    /// can't drive a later recording's HUD. See awaitDeviceLive(generation:).
    private var warmingGeneration = 0

    init(
        appState: AppState,
        audio: AudioCapture = AudioCapture(voiceFailures: VoiceProcessingFailures(defaults: .standard)),
        injector: TextInjector = TextInjector(),
        captureWorker: CaptureWorker? = nil
    ) {
        self.appState = appState
        self.audio = audio
        self.captureWorker = captureWorker ?? CaptureWorker(audio: audio)
        self.injector = injector

        // W4-T2: stream the tap's live input levels into the HUD waveform.
        // AudioCapture delivers on the main queue (throttled ~24 Hz); forward it
        // to the pill when metering is on. A strictly cosmetic side channel.
        self.audio.onLevel = { [weak self] level in
            MainActor.assumeIsolated {
                guard let self = self, self.showHUD else { return }
                self.hud?.update(level: level)
            }
        }
    }

    /// The model is on this Mac and nothing says that it can't start. Wired by
    /// the coordinator.
    var modelCanLoad: () -> Bool = { true }
    /// Called when a press was turned away by `pressBlocked`: try once more what
    /// may work now. Wired by the coordinator.
    var retrySetup: () -> Void = {}

    /// The model was taken off this Mac: give back its memory, and load it
    /// again if it returns (the next `start()`).
    func modelRemoved() {
        didWarmSidecar = false
        guard let sidecar else { return }
        DispatchQueue.global(qos: .utility).async { sidecar.close() }
    }

    /// Install the push-to-talk tap. Idempotent. If the tap can't be created
    /// (Input Monitoring not granted), we log and stay dormant — the app keeps
    /// running so onboarding can prompt for the grant later. Never throws to
    /// the caller (failure philosophy: never crash).
    func start() {
        installHotkey()
        installUndoHotkey()
        warmSidecarIfNeeded()
        kept.onRetry = { [weak self] in self?.retryKept() }
    }

    /// Build + start the tap on the current `hotkeyChords`. Idempotent (no-op if
    /// a tap is already live). If tap creation fails (Input Monitoring not yet
    /// granted) we log and stay dormant — a later `start()` retries, so the app
    /// picks up the grant without a relaunch once onboarding prompts for it.
    private func installHotkey() {
        guard hotkey == nil else { return }
        let monitor = HotkeyMonitor(
            chords: shortcutBindings.dictation,
            onPress: { [weak self] in
                // Fires on the tap thread — hop to main (FIFO) for AppState.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.handlePress() }
                }
            },
            onRelease: { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.handleRelease() }
                }
            }
        )
        do {
            try startTap(monitor)
            hotkey = monitor
        } catch {
            NSLog("%@", "OLIV DictationController: hotkey monitor could not start (\(error)) — "
                + "push-to-talk disabled until Input Monitoring is granted")
        }
        installVoiceEditHotkeys()
    }

    /// Which tap each shortcut gets, for the current push-to-talk, undo and
    /// voice-editing settings. Overlapping voice-editing shortcuts are paused.
    var shortcutBindings: ShortcutBindings {
        VoiceEditPolicy.bindings(voiceEdit, pushToTalk: hotkeyChords, undo: undoHotkeyChord)
    }

    /// (Re)install the hold-to-talk taps for translation and Command mode.
    private func installVoiceEditHotkeys() {
        translateHotkey?.stop()
        translateHotkey = nil
        commandHotkey?.stop()
        commandHotkey = nil
        let bindings = shortcutBindings
        installedBindings = bindings
        for (chord, shortcut) in [(bindings.translation, HoldShortcut.translation),
                                  (bindings.command, .command)] {
            guard let chord else { continue }
            let monitor = HotkeyMonitor(
                chords: [chord],
                onPress: { [weak self] in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.handlePress(shortcut) } }
                },
                onRelease: { [weak self] in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.handleRelease(shortcut) } }
                })
            do {
                try startTap(monitor)
                if shortcut == .command { commandHotkey = monitor } else { translateHotkey = monitor }
            } catch {
                NSLog("%@", "OLIV DictationController: \(shortcut) hotkey could not start (\(error))")
            }
        }
    }

    /// Rebuild the hold-to-talk taps when what they should listen for has
    /// changed: any shortcut (push-to-talk, undo, Command mode, translation)
    /// can pause or free another. No-op before start().
    private func refreshHoldTaps() {
        guard let installed = installedBindings, shortcutBindings != installed else { return }
        hotkey?.stop()
        hotkey = nil
        installHotkey()
    }

    /// Live-apply voice-editing settings. The translation chord moves between
    /// taps, so the push-to-talk tap is rebuilt too when it changes.
    func applyVoiceEdit(_ config: VoiceEditConfiguration) {
        guard config != voiceEdit else { return }
        voiceEdit = config
        refreshHoldTaps()
    }

    /// Live-apply push-to-talk chords (Settings › General): tear the current tap
    /// down and install a fresh one. The monitor's stop() fires a balancing
    /// release if a hold was in flight, so no stuck-recording state survives
    /// the swap. No-op when the chord set is unchanged and a tap is live.
    func applyHotkeys(_ chords: [HotkeyChord]) {
        let next = chords.isEmpty ? [HotkeyChord.default] : chords
        if next == hotkeyChords, hotkey != nil { return }
        hotkeyChords = next
        hotkey?.stop()
        hotkey = nil
        installHotkey()
        // PTT change may newly collide with (or free) the undo binding.
        undoHotkey?.stop()
        undoHotkey = nil
        installUndoHotkey()
    }

    /// Single-key convenience (tests / callers that only set primary).
    func applyHotkey(_ key: HotkeyKey) {
        applyHotkeys([HotkeyChord(key: key)])
    }

    /// Live-apply the undo binding. Tears down / reinstalls the undo tap.
    /// Passing nil (or a chord that collides with push-to-talk) disables undo.
    func applyUndoHotkey(_ chord: HotkeyChord?) {
        if chord == undoHotkeyChord, undoHotkey != nil || chord == nil { return }
        undoHotkeyChord = chord
        undoHotkey?.stop()
        undoHotkey = nil
        installUndoHotkey()
        // Undo takes part in the overlap rules for Command mode and
        // translation: a new undo shortcut can pause or free them.
        refreshHoldTaps()
    }

    /// Install the momentary undo tap. Skips when unset, or when the chord is
    /// also a push-to-talk binding (both would fire and fight each other).
    private func installUndoHotkey() {
        guard undoHotkey == nil else { return }
        guard let chord = undoHotkeyChord else { return }
        if hotkeyChords.contains(chord) {
            NSLog("%@", "OLIV DictationController: undo hotkey \(chord.displayName) "
                + "matches a push-to-talk binding — undo disabled until rebound")
            return
        }
        let monitor = HotkeyMonitor(
            chords: [chord],
            onPress: { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.handleUndo() }
                }
            },
            onRelease: { /* momentary — undo fires on press only */ },
            // Swallow the letter key while modifiers are held so Ctrl+Shift+Z
            // does not also land in the host app as Redo.
            swallowsMatchedKeyEvents: true
        )
        do {
            try startTap(monitor)
            undoHotkey = monitor
        } catch {
            NSLog("%@", "OLIV DictationController: undo hotkey could not start (\(error))")
        }
    }

    /// Undo the last auto-pasted dictation by synthesizing Cmd+Z. One-shot:
    /// a successful undo clears the remembered text so a second press doesn't
    /// keep eating the user's own edits.
    func handleUndo() {
        // Never interrupt an in-flight utterance — the user is mid-dictate.
        guard appState.status == .idle else { return }
        guard let text = lastPastedText, !text.isEmpty else {
            hud?.notice(String(localized: "Nothing to take back"), systemImage: "arrow.uturn.backward")
            return
        }
        let result = injector.undo()
        if result.posted {
            // Remember the undone text for auto-learn: if the user redictates
            // within the window, the diff becomes an inbox PROPOSAL (the store
            // gates on the toggle + history; approval is still required).
            lastUndoneForLearn = (text, Date())
            lastPastedText = nil
            hud?.notice(String(localized: "Took back the last text"), systemImage: "arrow.uturn.backward")
        } else {
            hud?.notice(String(localized: "Couldn’t take it back. Press ⌘Z"), systemImage: "exclamationmark.triangle.fill")
        }
    }

    /// Test / diagnostics seam: is there a remembered paste that undo would act on?
    var hasUndoablePaste: Bool {
        guard let text = lastPastedText else { return false }
        return !text.isEmpty
    }

    /// Auto-learn seam (proposal-only): diff an undone paste (`old`) against
    /// its redictation (`new`) and stage inbox candidates. One-shot — consumes
    /// the undo marker. No-op when the undo is older than
    /// `autoLearnWindowSeconds`, when no store is wired, or when the store's
    /// gates (auto-learn toggle, history retention) reject the proposals.
    /// Never learns silently — every candidate still needs user approval.
    /// Returns the first newly staged suggestion, for the HUD to announce.
    @discardableResult
    func noteUndoThenRedictate(old: String, new: String) -> AutoLearnCandidate? {
        let undoneAt = lastUndoneForLearn?.at
        lastUndoneForLearn = nil
        guard let at = undoneAt,
              Date().timeIntervalSince(at) <= autoLearnWindowSeconds else { return nil }
        guard let store = autoLearnSettings else { return nil }
        let proposals = AutoLearn.proposeFromUndoRedo(oldFinal: old, newFinal: new)
        guard !proposals.isEmpty else { return nil }
        return store.proposeAutoLearnCandidates(proposals).first
    }

    /// Fold the global cleanup switch and the per-app verbatim list into the
    /// single `cleanup` flag one utterance carries — the Swift port of
    /// app/dictation.py's per-app precedence (W2-T3):
    ///   • global OFF  ⇒ cleanup:false EVERYWHERE (the switch always wins; a
    ///     per-app entry can only REFINE a globally-on config, never turn it on);
    ///   • else the frontmost app's bundle id ∈ verbatimApps ⇒ verbatim bypass
    ///     = cleanup:false for THIS utterance (the collapsed "off" entry);
    ///   • else cleanup:true.
    /// Bundle ids match case-insensitively (macOS treats them so — both sides
    /// lowercased). A nil/empty frontmost id is "unknown app" ⇒ the global (on)
    /// behavior, exactly like a missing config key; never crashes.
    /// `nonisolated` — a pure function of its arguments, so it needs no main
    /// actor (callable from the release path AND from hermetic tests).
    nonisolated static func resolveCleanup(globalEnabled: Bool,
                                           verbatimApps: Set<String>,
                                           frontmostBundleID: String?) -> Bool {
        guard globalEnabled else { return false }
        guard let bid = frontmostBundleID?.lowercased(), !bid.isEmpty else { return true }
        return !verbatimApps.contains(bid)
    }

    /// Front-load the sidecar's models at app start, or once they are
    /// downloaded, NON-BLOCKING: loading takes seconds from a cold disk, so it
    /// runs on a background queue and the app stays responsive. A failed warm is
    /// non-fatal — STT/cleanup just load lazily on the first dictate. Idempotent.
    private func warmSidecarIfNeeded() {
        guard !Self.isRemote(sttEngine), let sidecar = sidecar, !didWarmSidecar, modelCanLoad() else { return }
        didWarmSidecar = true
        let engine = sttEngine
        let cleanup = cleanupEnabled
        // Reap the child promptly on quit. Use the NON-BLOCKING terminateNow():
        // close() takes the serial requestQueue, which an in-flight warm holds for
        // the whole model load, so it would freeze the main thread on quit ("not
        // responding"). terminateNow() SIGKILLs the child off-queue; it also
        // EOF-exits when our pipe closes, so we never orphan.
        // Once: the model may be loaded again.
        if quitObserver == nil {
            quitObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: nil
            ) { _ in sidecar.terminateNow() }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                // Option B: opt into the async Gemma warm. The sidecar loads STT
                // synchronously and returns after ~STT-load (~2s) while Gemma loads
                // on a daemon thread, so SidecarClient's serial requestQueue — held
                // for the WHOLE warm exchange (see terminateNow above) — is released
                // ~2s after launch instead of ~6.8s, making dictation serviceable
                // that much sooner. A pure-Thai dictate in the load window gate-skips
                // Gemma (never blocks); a code-switched one blocks on the model lock
                // until the load finishes, then runs at full quality.
                let warm = try sidecar.warm(engine: engine, cleanup: cleanup,
                                            backgroundCleanup: true)
                if warm.cleanupWarming {
                    NSLog("%@", "OLIV sidecar warmed: stt=\(warm.tSTTLoad)s, cleanup warming in background")
                } else {
                    NSLog("%@", "OLIV sidecar warmed: stt=\(warm.tSTTLoad)s cleanup=\(warm.tCleanupLoad)s")
                }
            } catch {
                NSLog("%@", "OLIV sidecar warm failed (\(error)) — STT/cleanup will load "
                    + "lazily on the first dictate")
            }
        }
    }

    /// Tear down the tap. The monitor's stop() fires a balancing release if a
    /// hold was active; guard against that leaving a stuck state by resetting to
    /// idle here.
    ///
    /// `immediate` is the QUIT path: the output-volume restore is written
    /// synchronously instead of faded, because a fade does not survive process
    /// exit and the user would get their music back only at the next launch.
    func stop(immediate: Bool = false) {
        warmingGeneration &+= 1
        cleanupPrewarm?.finish()
        cleanupPrewarm = nil
        stopPreview()
        stopWorkAhead()
        let request = captureRequest ?? stoppingRequest
        captureRequest = nil
        stoppingRequest = nil
        request?.cancel()
        processingTask?.cancel()
        processingTask = nil
        dropScreenCapture()
        hotkey?.stop()
        hotkey = nil
        undoHotkey?.stop()
        undoHotkey = nil
        commandHotkey?.stop()
        commandHotkey = nil
        translateHotkey?.stop()
        translateHotkey = nil
        installedBindings = nil
        if appState.status != .idle {
            appState.status = .idle
        }
        hud?.hide()
        recordingEngine = nil
        appState.activeEngineID = nil
        // no hotkey ⇒ nothing can dictate ⇒ don't hold the mic (or the volume)
        captureWorker.shutdown(request: request, immediate: immediate)
    }

    // MARK: Transitions (main actor)

    /// A press of `shortcut`. Push-to-talk translates in apps set to
    /// translate; the translation and Command mode shortcuts always do their
    /// own thing.
    func handlePress(_ shortcut: HoldShortcut = .pushToTalk) {
        // Respect the master toggle — off means the hotkey is ignored entirely.
        guard appState.dictationEnabled else { return }
        // Ignore a press we can't cleanly start from (mid-processing / already
        // recording); the state machine debounces at its level too. Mid-
        // processing gets a visible acknowledgement — 🧑 smoke found a silent
        // drop here reads as "the hotkey is flaky" when dictating back-to-back.
        guard appState.status == .idle else {
            if appState.status == .processing, showHUD { hud?.flashBusy() }
            return
        }
        // Say it before the user speaks, not after the words are lost.
        if let notice = pressBlocked?() {
            tell(notice)
            retrySetup()
            return
        }
        // With a server the model on this Mac is only needed to edit a text.
        if shortcut == .command, !cleanupModelReady() {
            let notice = VoiceEditRunner.needsModel
            say(notice.text, notice.symbol, duration: 5)
            return
        }

        appState.status = .recording
        recordingEngine = sttEngine
        appState.activeEngineID = sttEngine
        recordingShortcut = shortcut
        recordingMode = switch shortcut {
        case .pushToTalk: VoiceEditPolicy.dictationMode(bundleID: frontmostBundleID(),
                                                        translationApps: voiceEdit.translationApps)
        case .translation: .translate
        case .command: .command
        }
        hud?.setMode(recordingMode)
        warmingGeneration &+= 1   // retires any warming-poll left over from a prior press
        let generation = warmingGeneration
        let request = CaptureStartRequest()
        captureRequest = request
        let options = CaptureOptions(device: micDevice, echoCancellation: echoCancellation,
                                     duckOtherAudio: duckOtherAudio,
                                     retryVoiceProcessing: retryVoiceProcessing,
                                     maxSeconds: Self.captureSeconds(for: sttEngine))
        retryVoiceProcessing = false
        // Acknowledge the press before any Core Audio call. Device setup can
        // spend seconds waiting on macOS; it must never hold up UI or release.
        if showHUD { hud?.show(phase: .warming) }
        captureWorker.start(options: options, request: request) { [weak self] result in
            MainActor.assumeIsolated {
                self?.captureDidStart(result, request: request, generation: generation)
            }
        }
        // After the mic is on its way: reading the screen never delays it.
        startScreenCapture()
        let needsCleanup = recordingMode != .dictate || (!Self.isRemote(sttEngine) && Self.resolveCleanup(
            globalEnabled: cleanupEnabled, verbatimApps: verbatimApps,
            frontmostBundleID: frontmostBundleID()))
        if needsCleanup {
            cleanupPrewarm = cleanupPrewarmer?() ?? sidecar?.beginCleanupPrewarm()
        }
    }

    private func captureDidStart(_ result: Result<Void, Error>, request: CaptureStartRequest,
                                 generation: Int) {
        guard captureRequest === request, generation == warmingGeneration,
              appState.status == .recording else { return }
        switch result {
        case .success:
            awaitDeviceLive(generation: generation)
        case let .failure(error):
            cleanupPrewarm?.finish()
            cleanupPrewarm = nil
            // NEVER a silent no-op. This fires for real — an input device caught
            // mid-switch reports 0 Hz / 0 ch and the converter can't be built — and
            // a hotkey that does nothing, says nothing, and logs somewhere the user
            // will never look is precisely the failure mode this whole area exists
            // to kill.
            NSLog("%@", "OLIV DictationController: audio start failed (\(error)) — returning to idle")
            appState.status = .idle
            captureRequest = nil
            dropScreenCapture()
            recordingEngine = nil
            appState.activeEngineID = nil
            // Ungated by showHUD, like every other failure notice here: turning the
            // recording indicator off asks not to see a waveform, not to be kept in
            // the dark about a dictation that never happened.
            hud?.notice(.micFailed)
        }
    }

    /// Poll the capture for first-real-frame and flip the pill warming → recording.
    ///
    /// Self-cancelling twice over: it stops on any exit from `.recording`, and each
    /// press bumps `warmingGeneration` so a chain left in flight by a previous
    /// press (its 50 ms hop can outlive a quick press-release-press) retires
    /// instead of driving the new recording's HUD.
    private func awaitDeviceLive(generation: Int) {
        guard generation == warmingGeneration, appState.status == .recording else { return }
        if captureWorker.isDeviceLive {
            if showHUD { hud?.show(phase: .recording) }
            startPreview()
            startWorkAhead()
            if let seconds = captureWorker.startupSeconds {
                NSLog("OLIV microphone ready: startup=%.0fms", seconds * 1000)
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.awaitDeviceLive(generation: generation)
        }
    }

    /// A release of `shortcut`. Only the shortcut that started the recording
    /// ends it: holding push-to-talk and tapping the translation shortcut
    /// (whose press was ignored) must not cut the recording short.
    func handleRelease(_ shortcut: HoldShortcut = .pushToTalk) {
        // Only act on a release that ends an active recording. A balancing
        // release fired by stop() while already idle/processing is a no-op.
        guard appState.status == .recording, shortcut == recordingShortcut else { return }
        guard let request = captureRequest else { return }
        // First: the final pass must not queue behind a preview.
        stopPreview()
        stopWorkAhead()
        captureRequest = nil
        let cleanupPrewarm = self.cleanupPrewarm
        self.cleanupPrewarm = nil
        if !request.didStart && !request.failedToStart {
            request.cancel()
            cleanupPrewarm?.finish()
            // A quick tap cancels setup immediately. Cleanup remains serialized
            // behind the system call, but the UI can accept the next press now.
            captureWorker.cancelOpening(request: request)
            appState.status = .idle
            appState.activeEngineID = nil
            recordingEngine = nil
            dropScreenCapture()
            hud?.hide()
            return
        }
        stoppingRequest = request
        appState.status = .processing
        // Switch the SAME pill to the calm processing animation (no re-fade).
        if showHUD { hud?.show(phase: .processing) }

        let captureWorker = self.captureWorker
        let generation = warmingGeneration
        let injector = self.injector
        let hud = self.hud
        let transcriber = self.transcriber
        let appState = self.appState
        // Freeze the engine at press, so changing settings during a hold cannot
        // route a 10-minute local recording into the 2-minute remote provider.
        // The other way round counts at once: This Mac means nothing is sent.
        let pressed = recordingEngine ?? self.sttEngine
        let engine = Self.isRemote(pressed) && !Self.isRemote(sttEngine) ? sttEngine : pressed
        recordingEngine = nil
        let provider = Self.provider(engine: engine, sidecar: sidecar, apiConfiguration: olivAPIConfiguration,
                                     requests: server.requests)
        let captureSeconds = Self.captureSeconds(for: pressed)
        let screenCapture = self.screenCapture
        self.screenCapture = nil
        // Resolve cleanup ONCE, here at release (main actor), against the app the
        // user actually dictated into — NOT at paste time (see frontmostBundleID
        // / app/dictation.py). A per-app verbatim entry passes cleanup:false so
        // the sidecar returns raw, byte-identical (verbatim bypass).
        let frontmost = frontmostBundleID()
        let cleanup = DictationController.resolveCleanup(
            globalEnabled: cleanupEnabled,
            verbatimApps: verbatimApps,
            frontmostBundleID: frontmost)
        let mode = recordingMode
        recordingMode = .dictate
        // Command mode / translation, frozen here like everything else.
        let voiceBlock = VoiceEditPolicy.block(bundleID: frontmost, verbatimApps: verbatimApps)
        let commandReadable = mode == .command && voiceBlock == nil
        let releaseSecure = commandReadable && selectionReader.isSecureNow()
        var pendingJob: VoiceEditJob? = mode == .dictate ? nil : VoiceEditJob(
            mode: mode,
            block: voiceBlock,
            transformer: transformer ?? sidecar,
            reader: selectionReader,
            recentPaste: lastPastedText,
            modelReady: cleanupModelReady(),
            undoHint: undoHotkeyChord?.shortLabel,
            // Frozen now, on release: the selection itself is read only after
            // the microphone closes, and must still be this one. Never in a
            // verbatim app or password manager, which Command mode refuses
            // without reading anything.
            releaseFocus: commandReadable && !releaseSecure ? selectionReader.focusNow() : nil)
        pendingJob?.releaseSecure = releaseSecure
        let voiceJob = pendingJob
        let options = options(engine: engine, cleanup: cleanup, mode: mode)
        // This Mac in the server's stead: only if the user turned it on.
        let backup = Self.isRemote(engine) && server.thisMacHelps && thisMacReady()
            ? sidecar.map { (provider: SidecarDictationProvider(client: $0, engine: X1Profile.turboID),
                             options: self.options(engine: X1Profile.turboID, cleanup: cleanup, mode: mode)) }
            : nil

        // Off-main worker: bounded stop → transcribe → paste. Any failure here
        // is swallowed + logged; we always return to idle so the app can't get
        // stuck (port of DictationApp's never-crash / never-lose-text stance).
        // A1/A2: the worker now reports a ReleaseOutcome so a dropped utterance
        // (STT/comms failure) or a paste that couldn't be synthesized (missing
        // Accessibility / secure input) shows a brief HUD notice instead of
        // vanishing silently — the whole point of the reliability pass.
        // `self` is captured weakly ONLY to re-read historyEnabled at record
        // time (see below); everything else stays a release-time local.
        processingTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer { cleanupPrewarm?.finish() }
            let captured = await captureWorker.stop(request: request)
            guard !Task.isCancelled else { return }
            let samples = captured.samples
            // The capture ceiling truncated this utterance: the transcript still
            // pastes, but the user must be TOLD the tail was cut (never silent).
            let capped = captured.stats?.capped ?? false
            // Did the mic ever wake up during this hold? See CaptureStats.deviceLive.
            let deviceLive = captured.stats?.deviceLive ?? false
            let outcome: ReleaseOutcome
            // Menu "Last:" line — set on the sidecar path only (the transcriber
            // seam has no timings to report).
            var stats: LastDictationStats?
            // What actually went to the pasteboard — recorded into the menu
            // history below only when the utterance landed (never on failure).
            var pastedText: String?
            // Kept with the history entry for "Report a Wrong Result…".
            var details: TranscriptLog.Details?
            // Why the server (or this Mac) could not do it.
            var problem: Error?
            var dictionaryRevision: Int?
            // Command mode reads the selection now, before transcribing, while
            // it is certainly still there; a refusal ends the utterance early.
            var commandTarget: SelectionCapture?
            var voiceResult: VoiceEditResult?
            if let job = voiceJob, job.mode == .command, !samples.isEmpty {
                (commandTarget, voiceResult) = VoiceEditRunner.prepareCommand(job)
            }

            if let refusal = voiceResult {
                outcome = refusal.outcome
            } else if samples.isEmpty {
                // "Held the key without speaking" and "spoke into a mic that never
                // woke up" both land here with zero samples — but only one of them
                // is the user's doing. Collapsing them into a silent no-op is
                // exactly what made the Bluetooth dead-mic bug invisible.
                outcome = deviceLive || captured.cancelledBeforeStart ? .nothingToDo : .micNotReady
            } else if provider != nil || engine == OLIVAPIClient.engineID {
                do {
                    // Names on screen: only a walk that finished while the
                    // user spoke; otherwise this dictation goes without.
                    var options = options
                    options.screenText = screenCapture?.take() ?? []
                    let result: DictationResult
                    do {
                        // The key can be cleared while the user speaks. Never
                        // use an old one.
                        guard let provider else { throw OLIVAPIError.notSetUp }
                        result = try await provider.dictate(samples: samples, options: options)
                    } catch {
                        problem = error
                        guard !Task.isCancelled else { return }
                        guard let backup else { throw error }
                        result = try await backup.provider.dictate(samples: samples, options: backup.options)
                    }
                    guard !Task.isCancelled else { return }
                    dictionaryRevision = result.dictionaryRevision
                    if result.cleanupError != nil {
                        // Remote error strings may contain private text. Log only
                        // the fact of degradation and use the provider's final.
                        NSLog("OLIV: cleanup degraded — using the available transcript")
                    }
                    let text = result.textToPaste
                    if !text.isEmpty {
                        stats = LastDictationStats(chars: text.count,
                                                   sttSeconds: result.tSTT,
                                                   cleanupSeconds: result.tCleanup,
                                                   engineID: result.engineID,
                                                   microphoneStartupSeconds: captured.stats?.startupSeconds,
                                                   captureBackend: captured.stats?.backend.rawValue)
                        pastedText = text
                        details = TranscriptLog.Details(
                            result, engine: engine, cleanup: options.cleanup,
                            seconds: Double(samples.count) / AudioCapture.targetSampleRate)
                    }
                    if let job = voiceJob, !text.isEmpty {
                        // The transcript is an instruction (Command mode) or Thai
                        // to translate; what lands is the voice-edit result.
                        let edit = if job.mode == .command, let target = commandTarget {
                            VoiceEditRunner.finishCommand(instruction: text, target: target, job: job, injector: injector)
                        } else {
                            VoiceEditRunner.finishTranslation(transcript: text, job: job, injector: injector)
                        }
                        voiceResult = edit
                        pastedText = edit.pastedText
                        // The report then shows the instruction, the selection
                        // and the outcome, each under its own label.
                        details?.voiceEdit = edit.edit
                        outcome = edit.outcome
                    } else {
                        outcome = if !text.isEmpty {
                            DictationController.paste(text, with: injector)
                        } else if Self.heardNobody(result, samples: samples.count) {
                            .nothingHeard
                        } else {
                            .nothingToDo
                        }
                    }
                } catch {
                    problem = problem ?? error
                    outcome = .transcribeFailed
                }
            } else if let transcriber = transcriber {
                // W3-T2 fallback seam (tests / no sidecar): nil is "no-op", not a
                // user-facing failure.
                let text = await transcriber(samples)
                guard !Task.isCancelled else { return }
                if let text = text, !text.isEmpty {
                    pastedText = text
                    outcome = DictationController.paste(text, with: injector)
                } else {
                    outcome = .nothingToDo
                }
            } else {
                outcome = .nothingToDo
            }
            screenCapture?.cancel()   // not taken on these paths: stop the walk

            // Freeze the worker-local vars for the Sendable hop below (a captured
            // var in concurrent code is a Swift-6 error). The weak `self` binding
            // is itself a var — rebind it to a let for the same reason.
            let frozenStats = stats
            let frozenPastedText = pastedText
            let frozenDetails = details
            let frozenProblem = problem
            let frozenRevision = dictionaryRevision
            let frozenVoiceNotice = voiceResult?.notice
            let controller = self
            await MainActor.run {
                controller?.dictionarySync?.noteServerRevision(frozenRevision)
                guard controller?.warmingGeneration == generation else { return }
                controller?.processingTask = nil
                controller?.stoppingRequest = nil
                // Not text yet: the words are kept, whatever went wrong.
                if outcome == .transcribeFailed, mode != .command {
                    controller?.kept.keep(KeptRecording(samples: samples, mode: mode, cleanup: cleanup,
                                                        staysOnThisMac: !Self.isRemote(engine)))
                }
                appState.status = .idle
                appState.activeEngineID = nil
                if let stats = frozenStats { appState.lastDictation = stats }
                // History records only text that LANDED (pasted, or on the
                // clipboard awaiting ⌘V) and only while the toggle is on; a
                // dropped/empty utterance is not history. The knob is re-read
                // NOW, not captured at release: the user may flip history off
                // during the 1–2 s of processing, and recording with the stale
                // value would retain a transcript that clearTranscripts() just
                // promised was gone.
                if controller?.historyEnabled == true, let text = frozenPastedText,
                   outcome == .pastedOK || outcome == .pasteNeedsManual {
                    appState.recordTranscript(text, details: frozenDetails)
                }
                // Remember only a true auto-paste so undo's Cmd+Z matches what
                // landed at the cursor. pasteNeedsManual left text on the
                // clipboard — Cmd+Z would not reverse it.
                var suggestion: AutoLearnCandidate?
                if outcome == .pastedOK, let text = frozenPastedText, !text.isEmpty {
                    controller?.lastPastedText = text
                    // An undo followed by a redictation: stage the difference
                    // as auto-learn proposals (approval still required). A
                    // voice edit is not a redictation.
                    if mode == .dictate, let old = controller?.lastUndoneForLearn {
                        suggestion = controller?.noteUndoThenRedictate(old: old.text, new: text)
                    }
                }
                switch outcome {
                case .pastedOK, .nothingToDo:
                    if capped {
                        controller?.tell(.cutOff(minutes: Int(captureSeconds / 60)))
                    } else if let voice = frozenVoiceNotice {
                        controller?.say(voice.text, voice.symbol)
                    } else if let frozenProblem {
                        controller?.say(String(localized: "\(Self.brief(frozenProblem)) This Mac did it instead."),
                                        "desktopcomputer")
                    } else if let suggestion {
                        controller?.say(DictationController.suggestionNotice(suggestion), "sparkles", duration: 5)
                    } else {
                        hud?.hide()   // quick fade on completion
                    }
                case .micNotReady:
                    controller?.tell(.micNotReady)
                case .nothingHeard:
                    controller?.tell(.nothingHeard)
                case .transcribeFailed:
                    // Something is missing on this Mac: that is what to act on.
                    if let missing = controller?.pressBlocked?() {
                        controller?.tell(missing)
                        break
                    }
                    let brief = Self.brief(frozenProblem)
                    controller?.tell(.notTranscribed(mode == .command
                                                         ? String(localized: "\(brief) Your text is unchanged.")
                                                         : String(localized: "\(brief) Kept: OLIV menu › Try Again")))
                case .pasteNeedsManual:
                    if let voice = frozenVoiceNotice {
                        controller?.say(voice.text, "doc.on.clipboard")
                    } else {
                        controller?.tell(.textCopied)
                    }
                }
            }
        }
    }

    private func say(_ text: String, _ symbol: String, duration: TimeInterval = 2.4) {
        noticeObserver?(text)
        hud?.notice(text, systemImage: symbol, duration: duration)
    }

    /// No voice in the recording, or only a noise. Text that was heard and
    /// refused is not that. A hold under 1.5 seconds is a slip of the finger.
    nonisolated static func heardNobody(_ result: DictationResult, samples: Int) -> Bool {
        ["silent", "noise"].contains(result.gateReason) && Double(samples) >= 1.5 * AudioCapture.targetSampleRate
    }

    /// A notice that asks for something.
    private func tell(_ notice: HUDNotice) {
        noticeObserver?(notice.text)
        hud?.notice(notice)
    }

    /// What went wrong in a few words: a server's problem, or this Mac's.
    nonisolated static func brief(_ problem: Error?) -> String {
        (problem as? OLIVAPIError)?.brief ?? String(localized: "Couldn’t write it down.")
    }

    /// The options for `engine` with the settings as they are now.
    private func options(engine: String, cleanup: Bool, mode: DictationMode) -> DictationOptions {
        Self.dictationOptions(
            engine: engine, cleanup: cleanup, removeFillers: removeFillers,
            entries: dictionaryEntries, legacySnippets: legacySnippets,
            serverAppliesDictionary: dictionarySync?.serverAppliesDictionary == true,
            // A spoken instruction is never a formatting command.
            formatCommands: formatCommands && mode != .command, thaiFormat: thaiFormat,
            smart: smartMode && mode != .command)
    }

    // MARK: Trying again

    /// Turn the kept recordings into text, oldest first, where dictation runs
    /// now; what was spoken for this Mac stays on it. The text goes to the
    /// clipboard and to Recent, never into a window: by now the cursor may be
    /// anywhere. What fails again stays kept.
    func retryKept() {
        guard !kept.items.isEmpty else { return }
        guard appState.status == .idle else {
            if appState.status == .processing, showHUD { hud?.flashBusy() }
            return
        }
        let jobs = kept.items.map { recording in
            let engine = recording.staysOnThisMac ? X1Profile.turboID : sttEngine
            return (recording: recording, engine: engine,
                    provider: Self.provider(engine: engine, sidecar: sidecar, apiConfiguration: olivAPIConfiguration,
                                            requests: server.requests),
                    options: options(engine: engine, cleanup: recording.cleanup, mode: recording.mode))
        }
        let transformer = cleanupModelReady() ? (self.transformer ?? sidecar) : nil
        warmingGeneration &+= 1
        let generation = warmingGeneration
        appState.status = .processing
        appState.activeEngineID = jobs[0].engine
        hud?.setMode(jobs[0].recording.mode)
        if showHUD { hud?.show(phase: .processing) }
        processingTask = Task.detached(priority: .userInitiated) { [weak self] in
            var done: [(id: UUID, text: String, details: TranscriptLog.Details)] = []
            var problem: Error?
            var failed: Set<String> = []
            // What failed for one goes the same way for the next: only where
            // it was not tried yet is there still a chance.
            for job in jobs where !failed.contains(job.engine) {
                do {
                    guard let provider = job.provider else { throw OLIVAPIError.notSetUp }
                    let result = try await provider.dictate(samples: job.recording.samples, options: job.options)
                    var text = result.textToPaste
                    if job.recording.mode == .translate, !text.isEmpty {
                        text = VoiceEditRunner.translated(text, with: transformer)
                    }
                    done.append((job.recording.id, text, TranscriptLog.Details(
                        result, engine: job.engine, cleanup: job.options.cleanup, seconds: job.recording.seconds)))
                } catch {
                    problem = error
                    failed.insert(job.engine)
                }
                guard !Task.isCancelled else { return }
            }
            let (finished, failure) = (done, problem)
            let controller = self
            await MainActor.run {
                guard controller?.warmingGeneration == generation else { return }
                controller?.finishRetry(finished, failure)
            }
        }
    }

    private func finishRetry(_ done: [(id: UUID, text: String, details: TranscriptLog.Details)], _ problem: Error?) {
        processingTask = nil
        appState.status = .idle
        appState.activeEngineID = nil
        kept.remove(Set(done.map(\.id)))
        let texts = done.filter { !$0.text.isEmpty }
        if !texts.isEmpty {
            injector.inject(texts.map(\.text).joined(separator: "\n"), mode: .clipboardOnly)
            if historyEnabled { for item in texts { appState.recordTranscript(item.text, details: item.details) } }
            say(kept.items.isEmpty ? HUDNotice.textCopied.text
                    : String(localized: "Text is copied. \(kept.items.count) recordings are still waiting: OLIV menu › Try Again"),
                "doc.on.clipboard", duration: 5)
        } else if let problem {
            say(String(localized: "\(Self.brief(problem)) Kept: OLIV menu › Try Again"),
                "exclamationmark.triangle.fill", duration: 5)
        } else {
            say(String(localized: "OLIV heard no words in it"), "mic.badge.xmark")
        }
    }

    // MARK: Live preview (#26)

    private func startPreview() {
        guard livePreview, showHUD, previewSession == nil else { return }
        let engine = recordingEngine ?? sttEngine
        let pacer = previewPacer
        guard LivePreview.isEligible(engine: engine), pacer.isEnabled else { return }
        let sidecar = self.sidecar
        let transcribe: (([Float], String, Int) throws -> LivePreviewResult)?
        if let previewTranscriber {
            transcribe = previewTranscriber
        } else if let sidecar {
            let options = previewOptions(engine: engine)
            transcribe = { samples, engine, seq in
                try sidecar.preview(samples: samples, engine: engine, seq: seq, cleanup: options)
            }
        } else {
            transcribe = nil
        }
        guard let transcribe else { return }
        let cancel: (Int) -> Void = previewCanceller ?? { sidecar?.cancelPreviews(through: $0) }
        let worker = captureWorker
        let session = LivePreviewSession(pacer: pacer, turn: modelTurn, hooks: .init(
            latestSamples: { worker.copyLatestSamples(into: &$0) },
            transcribe: { samples, seq in try transcribe(samples, engine, seq) },
            cancel: cancel,
            show: { [weak self] session, line in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.showPreview(line, from: session) }
                }
            }))
        previewSession = session
        session.start()
    }

    /// The options for a preview's light cleanup (#46): what the final pass
    /// would use if the key came up now — the frontmost app's verbatim
    /// setting, the Dictionary, formatting — minus names on screen. The
    /// sidecar runs only the deterministic steps; never the cleanup model.
    func previewOptions(engine: String) -> DictationOptions {
        let cleanup = Self.resolveCleanup(globalEnabled: cleanupEnabled, verbatimApps: verbatimApps,
                                          frontmostBundleID: frontmostBundleID())
        return Self.dictationOptions(
            engine: engine, cleanup: cleanup, removeFillers: removeFillers,
            entries: dictionaryEntries, legacySnippets: legacySnippets,
            serverAppliesDictionary: dictionarySync?.serverAppliesDictionary == true,
            formatCommands: formatCommands && recordingMode != .command, thaiFormat: thaiFormat)
    }

    private func showPreview(_ line: LivePreviewLine, from session: LivePreviewSession) {
        guard previewSession === session, appState.status == .recording else { return }
        previewObserver?(line.text)
        hud?.update(preview: line)
    }

    /// Release (or teardown): no more previews, and the one in flight is
    /// cancelled out of band. Never waits.
    private func stopPreview() {
        previewSession?.stop()
        previewSession = nil
    }

    // MARK: Work ahead

    /// With the options as they are now: were they others at release, the
    /// worker would only write its text again.
    private func startWorkAhead() {
        let engine = recordingEngine ?? sttEngine
        guard workAhead == nil, LivePreview.isEligible(engine: engine), recordingMode != .command else { return }
        let worker: ([Float], DictationOptions, Bool) throws -> Int
        if let aheadWorker {
            worker = aheadWorker
        } else if let sidecar {
            worker = { try sidecar.ahead(samples: $0, engine: engine, options: $1, first: $2) }
        } else {
            return
        }
        let cleanup = Self.resolveCleanup(globalEnabled: cleanupEnabled, verbatimApps: verbatimApps,
                                          frontmostBundleID: frontmostBundleID())
        let options = options(engine: engine, cleanup: cleanup, mode: recordingMode)
        let capture = captureWorker, screen = screenCapture
        let work = WorkAhead(turn: modelTurn, hooks: .init(
            copy: { capture.copySamples(from: $0, into: &$1) },
            work: { samples, first in
                var options = options
                options.screenText = screen?.soFar ?? []
                return try worker(samples, options, first)
            }))
        workAhead = work
        work.start()
    }

    private func stopWorkAhead() {
        workAhead?.stop()
        workAhead = nil
    }

    /// "Remember “grafannah” → “Grafana”? Answer in My words".
    nonisolated static func suggestionNotice(_ candidate: AutoLearnCandidate) -> String {
        let change = candidate.correction.map { "“\($0)” → “\(candidate.word)”" } ?? "“\(candidate.word)”"
        return String(localized: "Remember \(change)? Answer in My words in OLIV", comment: "%@ is a word, or “heard” → “word”")
    }

    /// Engines that send audio to an OLIV server instead of the sidecar.
    nonisolated static func isRemote(_ engine: String) -> Bool {
        engine == OLIVAPIClient.engineID
    }

    nonisolated static func captureSeconds(for engine: String) -> TimeInterval {
        isRemote(engine) ? OLIVAPIClient.maxCaptureSeconds : AudioCapture.maxCaptureSeconds
    }

    nonisolated static func provider(engine: String, sidecar: SidecarClient?,
                                     apiConfiguration: OLIVAPIConfiguration?,
                                     requests: OLIVAPIRequestState = .shared) -> DictationProviding? {
        if engine == OLIVAPIClient.engineID {
            return apiConfiguration.map { OLIVAPIClient(configuration: $0, state: requests) }
        }
        return sidecar.map { SidecarDictationProvider(client: $0, engine: engine) }
    }

    /// Dictionary routing, frozen at release: local engines get the entries;
    /// the OLIV API applies its own synced copy, and only a server without
    /// dictionary sync (or one not confirmed yet) gets derived vocabulary /
    /// replacements instead.
    nonisolated static func dictationOptions(
        engine: String, cleanup: Bool, removeFillers: Bool,
        entries: [DictionaryEntry], legacySnippets: [String: String],
        serverAppliesDictionary: Bool, formatCommands: Bool, thaiFormat: Bool,
        smart: Bool = false
    ) -> DictationOptions {
        let remote = isRemote(engine)
        let deriveForServer = remote && !serverAppliesDictionary
        // Snippets kept from 0.2.0 apply on every engine, after the
        // dictionary (a dictionary correction wins the same phrase).
        let replacements = (deriveForServer ? DictionaryEntry.replacements(from: entries) : [:])
            .merging(legacySnippets) { dictionary, _ in dictionary }
        return DictationOptions(
            cleanup: cleanup, removeFillers: removeFillers,
            replacements: replacements,
            vocabulary: deriveForServer ? DictionaryEntry.vocabulary(from: entries) : [],
            formatCommands: formatCommands && !remote,
            // Text kept word for word keeps its numbers as they were said.
            thaiFormat: thaiFormat && cleanup,
            dictionary: remote ? [] : entries,
            smart: smart && cleanup && !remote)
    }

    /// Paste `text` and classify the result for the end-of-utterance HUD notice
    /// (A2): a synthesized Cmd+V is `pastedOK`; a `usedFallback` result (missing
    /// Accessibility OR active secure input — the text is on the clipboard but
    /// wasn't pasted) is `pasteNeedsManual` so the user is told to ⌘V. `nonisolated`
    /// + pure over its arguments so it runs on the off-main worker (and is
    /// unit-testable with an injector whose access/secure-input seams are faked).
    nonisolated static func paste(_ text: String, with injector: TextInjector) -> ReleaseOutcome {
        injector.inject(text).usedFallback ? .pasteNeedsManual : .pastedOK
    }
}

private extension TranscriptLog.Details {
    init(_ result: DictationResult, engine: String, cleanup: Bool, seconds: Double) {
        self.init(raw: result.raw, engineID: result.engineID ?? engine, cleanup: cleanup,
                  llmRan: result.llmRan, gateReason: result.gateReason,
                  guardrailFlag: result.guardrailFlag, cleanupFailed: result.cleanupError != nil,
                  sttSeconds: result.tSTT, cleanupSeconds: result.tCleanup, audioSeconds: seconds)
    }
}

/// What the release worker ended up doing — drives the end-of-utterance HUD
/// feedback (A1/A2). Success/empty hide the pill; the two failure cases show a
/// brief notice so a dropped utterance or an un-synthesized paste is never silent.
enum ReleaseOutcome: Equatable {
    case pastedOK
    case nothingToDo               // no audio captured / empty transcript
    case micNotReady               // the input device never delivered a real frame
    case nothingHeard              // a real hold, and nobody spoke in it
    case transcribeFailed          // STT or comms failed → recording kept
    case pasteNeedsManual          // text left on the clipboard; user must ⌘V
}
