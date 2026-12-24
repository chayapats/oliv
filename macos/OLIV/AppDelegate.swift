// App coordinator (W3-T4). Owns the shared state the menu and the window render
// (AppState, settings, permissions, models) and the DictationController, wires
// persisted settings into the live controller, and opens the window: at launch,
// when OLIV is opened again, and from the menu.
//
// Why an AppDelegate rather than pure SwiftUI scenes: a menu-bar-only
// (LSUIElement) app has no window by default, and showing one at launch +
// activating it reliably is squarely NSApplication territory (see
// MainWindowController).

import AppKit
import Combine
import Sparkle
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let appState = AppState()
    let settings: OLIVSettings
    let voiceEditSettings: VoiceEditSettings
    let permissions: PermissionsModel
    /// The OLIV X1 model on this Mac.
    let store: ModelStore
    /// While the model is given another try (`startModelAgain`).
    @Published var startsAgain = false
    let controller: DictationController
    /// Keeps the Dictionary in step with the OLIV server (and other devices).
    let dictionarySync: DictionarySync
    /// Last API configuration pushed to sync; a change triggers a resync.
    private var syncedAPIConfiguration: OLIVAPIConfiguration?

    /// Sparkle: checks for a new version in the background on its own schedule
    /// (SUFeedURL and SUEnableAutomaticChecks in Info.plist) and shows its own
    /// window. Only in the running app: never in tests, screenshots or the
    /// headless runs.
    private let updater: SPUStandardUpdaterController?
    /// False while a check is running. For the menu item and Settings.
    @Published private(set) var canCheckForUpdates = false
    private var modelChanges: AnyCancellable?

    private let launch: LaunchHistory
    let firstRun: FirstRunModel
    lazy var mainWindow = MainWindowController(
        onClose: { [weak self] in self?.refreshReadiness() },
        content: { [unowned self] in self.mainWindowContent() })
    private let resultReport = ResultReportWindowController()

    override convenience init() {
        // Before anything else: if a previous run was killed while it had the
        // output volume ducked for a dictation, give the user their volume back.
        // A no-op on every normal launch (see OutputDucker.restoreOrphaned).
        OutputDucker.restoreOrphaned()
        // Before the settings exist: they write their defaults at once, and a
        // new Mac would then look like one with an older OLIV.
        let launch = LaunchHistory()
        self.init(launch: launch, settings: .shared, voiceEditSettings: .shared,
                  permissions: PermissionsModel(), store: .shared, updates: true)
    }

    /// Screenshots and tests bring their own throwaway state.
    init(launch: LaunchHistory, settings: OLIVSettings, voiceEditSettings: VoiceEditSettings,
         permissions: PermissionsModel, store: ModelStore, updates: Bool = false,
         dictionarySync: DictionarySync? = nil, makeController: ((AppState) -> DictationController)? = nil) {
        self.dictionarySync = dictionarySync ?? DictionarySync()
        self.launch = launch
        self.settings = settings
        self.voiceEditSettings = voiceEditSettings
        self.permissions = permissions
        self.store = store
        updater = updates ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil,
                                                         userDriverDelegate: nil) : nil
        firstRun = FirstRunModel(
            arrival: launch.arrival, permissionsGranted: permissions.allGranted, place: settings.place,
            modelReady: store.isReady, serverSet: settings.olivAPIConfiguration != nil,
            onFinish: { launch.finish() })

        let state = appState
        let ctrl = makeController?(state) ?? DictationController(appState: state)
        // W3-T3/T4: delegate orchestration + text to the Rust worker (bundled runtime
        // or locally built native workers during development). Cheap to construct; the
        // child spawns lazily on the first warm/dictate.
        ctrl.sidecar = SidecarClient(tier: settings.polisherTier)
        // W4-T2: the floating recording HUD. Constructed here (real-app path
        // only — the e2e harness never builds AppDelegate); the NSPanel itself is
        // created lazily on first show, so nothing appears until a recording.
        ctrl.hud = RecordingHUDController()
        controller = ctrl
        super.init()

        // Seed the controller from persisted settings — WITHOUT touching the tap
        // (start() installs it after launch on the resolved keys).
        controller.hotkeyChords = settings.activeChords
        controller.undoHotkeyChord = settings.undoHotkeyChord
        controller.voiceEdit = voiceEditSettings.configuration
        controller.sttEngine = settings.engineID
        controller.olivAPIConfiguration = settings.olivAPIConfiguration
        controller.cleanupEnabled = settings.cleanupEnabled
        controller.sidecar?.setCleanupIdleSeconds(settings.cleanupMemoryMode.idleSeconds)
        controller.verbatimApps = settings.verbatimApps
        controller.removeFillers = settings.removeFillers
        controller.smartMode = settings.smartMode
        controller.dictionaryEntries = settings.dictionaryEntries
        controller.legacySnippets = settings.legacySnippets
        controller.formatCommands = settings.formatCommands
        controller.thaiFormat = settings.thaiFormat
        controller.screenNames = settings.screenNames
        controller.showHUD = settings.showRecordingIndicator
        controller.livePreview = settings.livePreview
        controller.micDevice = settings.micDevice
        controller.echoCancellation = settings.echoCancellation
        controller.duckOtherAudio = settings.duckOtherAudio
        controller.historyEnabled = settings.historyEnabled
        controller.modelCanLoad = { [weak self] in self.map { $0.store.isReady && $0.store.cannotStart == nil } ?? false }
        controller.retrySetup = { [weak self] in self?.startModelAgain() }
        controller.sidecar?.onCannotStart = { [weak self] reason in
            if let reason { NSLog("%@", "OLIV X1 cannot start: \(reason)") }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.store.cannotStart = reason
                    self?.refreshReadiness()
                }
            }
        }
        updater?.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)

        controller.dictionarySync = dictionarySync
        // Undo→redictate suggestions go to the settings inbox (gated there on
        // the auto-learn toggle and history; approval is always required).
        controller.autoLearnSettings = settings
        permissions.reopen = { [weak self] in self?.openAgainForPermissions() ?? false }
        // A press that can't work says why, instead of failing after a sentence.
        controller.pressBlocked = { [weak self] in
            guard let self else { return nil }
            self.permissions.refresh()
            return self.homeState.pressNotice(total: self.store.totalBytes)
        }

        // Live-apply: any settings change re-pushes into the running controller.
        settings.onChange = { [weak self] in self?.applyLiveSettings() }
        voiceEditSettings.onChange = { [weak self] in
            guard let self else { return }
            self.controller.applyVoiceEdit(self.voiceEditSettings.configuration)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()          // install the tap + kick off the non-blocking warm
        syncedAPIConfiguration = settings.serverInUse
        dictionarySync.attach(to: settings)
        store.resumeDownload()
        refreshReadiness()
        // Load the model as soon as it is here, and let go of it when it goes.
        modelChanges = store.$state.map { $0 == .ready }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                MainActor.assumeIsolated {
                    if !ready { self?.controller.modelRemoved() }
                    self?.refreshReadiness()
                }
            }
        if let page = AppLanguage.pageToReopen() {
            showMainWindow(page)
        } else if LaunchHistory.opensWindow(arrival: launch.arrival, atLogin: LaunchHistory.startedAtLogin,
                                            works: !firstRun.isActive && homeState.works) {
            showMainWindow()
        }
    }

    /// OLIV opened again while it runs (Finder, Spotlight, the Dock).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return false
    }

    /// What Home, the menu and the pill say about dictation right now.
    var homeState: HomeState {
        .current(appState: appState, settings: settings, permissions: permissions, store: store)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting mid-hold must not leave the mic open or the user's music
        // ducked. `immediate` makes the volume restore SYNCHRONOUS: the normal
        // path fades it back on a private queue, and a fade does not survive
        // process exit — the user would be left quiet until the next launch's
        // recovery. Idempotent; a no-op when nothing is recording.
        controller.stop(immediate: true)
    }

    /// Push live settings into the running controller. Engine / cleanup /
    /// verbatim take effect on the NEXT utterance (read at release); a hotkey
    /// change restarts the tap immediately.
    private func applyLiveSettings() {
        controller.sttEngine = settings.engineID
        controller.olivAPIConfiguration = settings.olivAPIConfiguration
        controller.cleanupEnabled = settings.cleanupEnabled
        controller.sidecar?.setCleanupIdleSeconds(settings.cleanupMemoryMode.idleSeconds)
        controller.verbatimApps = settings.verbatimApps
        controller.removeFillers = settings.removeFillers
        controller.smartMode = settings.smartMode
        controller.dictionaryEntries = settings.dictionaryEntries
        controller.legacySnippets = settings.legacySnippets
        controller.formatCommands = settings.formatCommands
        controller.thaiFormat = settings.thaiFormat
        controller.screenNames = settings.screenNames
        controller.showHUD = settings.showRecordingIndicator
        if !settings.showRecordingIndicator { controller.hud?.hide() }
        controller.livePreview = settings.livePreview
        controller.micDevice = settings.micDevice
        controller.echoCancellation = settings.echoCancellation
        controller.duckOtherAudio = settings.duckOtherAudio
        controller.historyEnabled = settings.historyEnabled
        // Toggle OFF clears what's already retained immediately (the user just
        // said "stop keeping these"). Idempotent, so re-running on every
        // settings change is harmless.
        if !settings.historyEnabled { appState.clearTranscripts() }
        controller.applyHotkeys(settings.activeChords)
        controller.applyUndoHotkey(settings.undoHotkeyChord)
        let tier = settings.polisherTier
        let modelChanged = controller.sidecar?.setModelEnvironment(X1Profile.folders.workerEnvironment(tier)) ?? false
        if modelChanged {
            controller.hud?.notice(
                String(localized: "Getting OLIV X1 ready…"),
                systemImage: tier.systemImage
            )
            let sidecar = controller.sidecar
            let engine = settings.engineID
            let cleanup = settings.cleanupEnabled
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let warm = try sidecar?.warm(engine: engine, cleanup: cleanup, backgroundCleanup: true)
                    NSLog("%@", "OLIV switched polisher profile to \(tier.rawValue): stt=\(warm?.tSTTLoad ?? 0)s")
                } catch {
                    NSLog("%@", "OLIV polisher profile warm failed for \(tier.rawValue): \(error)")
                }
            }
        }
        if settings.serverInUse != syncedAPIConfiguration {
            syncedAPIConfiguration = settings.serverInUse
            dictionarySync.configurationChanged()
        }
        refreshReadiness()
    }

    /// Re-scan permissions + models and retry the hotkey tap (in case Input
    /// Monitoring was just granted).
    func refreshReadiness() {
        permissions.refresh()
        store.refresh()
        controller.start()   // idempotent; a no-op if the tap is already live
    }

    /// Menu and Settings: "Check for Updates…".
    func checkForUpdates() { updater?.checkForUpdates(nil) }

    /// The model could not start, and the user pressed the key again, or "Try
    /// again" on Home: it may have been passing. The press after this one
    /// works if it was.
    func startModelAgain() {
        guard store.isReady, store.cannotStart != nil, !settings.usesOLIVAPI, !startsAgain,
              let sidecar = controller.sidecar else { return }
        startsAgain = true
        let cleanup = settings.cleanupEnabled
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? sidecar.warm(cleanup: cleanup, backgroundCleanup: true)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.startsAgain = false } }
        }
    }

    /// Menu "Copy last text": copy that transcript back to the clipboard.
    /// Copy-only BY DESIGN (locked decision) — never synthesize a paste; the
    /// HUD tells the user to ⌘V wherever their cursor is.
    func copyTranscript(_ entry: TranscriptLog.Entry) {
        copyToClipboard(entry.text, notice: String(localized: "Copied. Press ⌘V to paste"))
    }

    /// "Report a Wrong Result": show the preview for one recent text.
    /// The browser opens only from the preview's button (ResultReportDraft).
    func reportTranscript(_ entry: TranscriptLog.Entry) {
        let info = Bundle.main.infoDictionary
        let report = ResultReport.mac(
            entry: entry,
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "?",
            build: info?["CFBundleVersion"] as? String ?? "?",
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString)
        resultReport.show(ResultReportDraft(report: report, open: { NSWorkspace.shared.open($0) }))
    }

    /// Shared clipboard+HUD glue for the menu's copy actions — one place to
    /// change if OLIV ever marks its pasteboard writes (e.g. transient types
    /// for clipboard managers).
    private func copyToClipboard(_ text: String, notice: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        controller.hud?.notice(notice, systemImage: "doc.on.clipboard")
    }

    /// "Copy Diagnostics": put the support report on the clipboard. Glue
    /// only — the report body is the pure Diagnostics.report; this assembles
    /// live values (after a refresh, so grants/models are current) and confirms
    /// via the HUD.
    func copyDiagnostics() {
        refreshReadiness()
        let info = Bundle.main.infoDictionary
        let report = Diagnostics.report(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "?",
            build: info?["CFBundleVersion"] as? String ?? "?",
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            engineID: settings.engineID,
            // The RESOLVED keys — a malformed stored id falls back to the
            // default, and the report must name what the tap actually
            // listens on, not what defaults happens to hold.
            hotkeyID: settings.activeChords.map(\.displayName).joined(separator: " | "),
            cleanupEnabled: settings.cleanupEnabled,
            removeFillers: settings.removeFillers,
            formatCommands: settings.formatCommands && !settings.usesOLIVAPI,
            thaiFormat: settings.thaiFormat,
            echoCancellation: settings.echoCancellation,
            duckOtherAudio: settings.duckOtherAudio,
            microphone: permissions.microphone,
            inputMonitoring: permissions.inputMonitoring,
            accessibility: permissions.accessibility,
            model: store.state,
            modelFolder: X1Profile.folders.root.path,
            cannotStart: store.cannotStart,
            lastDictation: appState.lastDictation,
            olivAPIEnabled: settings.olivAPIConfiguration != nil)
        copyToClipboard(report, notice: String(localized: "Details copied"))
    }
}
