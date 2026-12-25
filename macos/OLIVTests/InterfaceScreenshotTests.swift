// Offscreen renders of the Mac interface — every page and state of the window,
// the wrong-result report, the menu and the recording pill — for checking a
// translation for truncation or clipped Thai vowels and tone marks. Nothing is
// shown on screen and no real settings, Keychain items, hotkeys, network or
// microphone are touched.
//
// Skipped unless OLIV_SCREENSHOT_DIR is set. To render the Thai interface:
//
//   TEST_RUNNER_OLIV_SCREENSHOT_DIR=/tmp/oliv-th \
//   xcodebuild test -project macos/OLIV.xcodeproj -scheme OLIV \
//     -destination 'platform=macOS,arch=arm64' -testLanguage th -testRegion TH \
//     -only-testing:OLIVTests/InterfaceScreenshotTests
//
// Add TEST_RUNNER_OLIV_SCREENSHOT_APPEARANCE=dark for dark mode; file names
// then start with `<language>-dark-`. testReadmeArt renders the real pill
// frames and the report window the README's images are built from.

import AppKit
import SwiftUI
import XCTest
@testable import OLIV

@MainActor
final class InterfaceScreenshotTests: XCTestCase {
    private var outputDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["OLIV_SCREENSHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("set OLIV_SCREENSHOT_DIR to render the interface")
        }
        WindowInUse.draw()
        outputDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        suiteName = "oliv.tests.screenshots.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        WindowInUse.stop()
        if let suiteName { defaults?.removePersistentDomain(forName: suiteName) }
    }

    private var language: String { Bundle.main.preferredLocalizations.first ?? "en" }

    private var dark: Bool { ProcessInfo.processInfo.environment["OLIV_SCREENSHOT_APPEARANCE"] == "dark" }

    /// `<language>-` or `<language>-dark-`.
    private var prefix: String { dark ? "\(language)-dark-" : "\(language)-" }

    /// `transparent` leaves out the window background (the pill floats over
    /// other windows).
    private func render<V: View>(_ view: V, size: CGSize, name: String,
                                 transparent: Bool = false) throws {
        let root = view
            .environment(\.locale, Locale(identifier: language))
            .frame(width: size.width, height: size.height)
            .background(transparent ? Color.clear : Color(nsColor: .windowBackgroundColor))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if transparent {
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // Let onAppear, timers and async layout settle before drawing.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        hosting.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: outputDir.appendingPathComponent("\(prefix)\(name).png"))
        window.contentView = nil
    }

    // MARK: The window

    /// One picture's state. Everything a page reads is made here.
    private struct Scene {
        var name: String
        var page = MainPage.home
        var size = MainWindowController.defaultSize
        var textScale = 1.0
        var arrival = Arrival.known
        var granted = Set(PermissionKind.allCases)
        /// "Allow" was pressed for these before.
        var asked: Set<PermissionKind> = []
        /// The user said no in macOS's box.
        var microphoneDenied = false
        var reopening = false
        var model = ModelStoreState.ready
        /// What the models of OLIV 0.2 take on this Mac.
        var oldModels: Int64 = 0
        var cannotStart: String?
        var texts = Scene.texts
        var serverAnswers = true
        /// Last changes before the picture is taken.
        var prepare: @MainActor (AppDelegate, FixingModel) -> Void = { _, _ in }

        static let texts = ["ตัว build fail เพราะ dependency version ไม่ตรง",
                            "พรุ่งนี้ sync กันก่อน meeting แล้วค่อย align กับ client นะ"]
    }

    private static let total: Int64 = 4_003_594_557
    private static let oldModels: Int64 = 4_800_000_000
    private static let noSpace = ModelStoreState.failed(.notEnoughSpace(needed: total, free: 1_250_000_000))

    /// The real window, chrome included, drawn without being put on screen.
    private func shoot(_ scene: Scene) throws {
        let name = "\(suiteName!).\(scene.name)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(scene.textScale, forKey: TextScale.key)
        switch scene.arrival {
        case .fresh: break
        case .started: defaults.set("new", forKey: LaunchHistory.firstRunKey)
        case .fromOldApp: defaults.set("old", forKey: LaunchHistory.firstRunKey)
        case .updated, .known: defaults.set("done", forKey: LaunchHistory.firstRunKey)
        }
        let launch = LaunchHistory(defaults: defaults, version: "0.3.0")
        func status(_ kind: PermissionKind) -> PermissionStatus { scene.granted.contains(kind) ? .granted : .denied }
        let coordinator = AppDelegate(
            launch: launch, settings: OLIVSettings(defaults: defaults, keychain: InMemoryKeychain()),
            voiceEditSettings: VoiceEditSettings(defaults: defaults),
            permissions: PermissionsModel(
                microphone: scene.granted.contains(.microphone) ? .granted : scene.microphoneDenied ? .denied : .notDetermined,
                inputMonitoring: status(.inputMonitoring), accessibility: status(.accessibility),
                asked: scene.asked, reopening: scene.reopening),
            store: ModelStore(state: scene.model, totalBytes: Self.total, oldModelsBytes: scene.oldModels,
                              cannotStart: scene.cannotStart, minutesLeft: 4))
        // Settings changed below must not reach a live tap or worker.
        coordinator.settings.onChange = nil
        coordinator.voiceEditSettings.onChange = nil
        // No worker is built for these tests; the scene says whether it can start.
        coordinator.controller.sidecar?.onCannotStart = nil
        // 10:42, and one that just arrived.
        let morning = Calendar.current.date(bySettingHour: 10, minute: 42, second: 0, of: Date()) ?? Date()
        for (index, text) in scene.texts.enumerated().reversed() {
            coordinator.appState.recordTranscript(text, date: index == 0 ? Date() : morning)
        }
        coordinator.appState.requestedPage = scene.page
        let fixing = FixingModel()
        scene.prepare(coordinator, fixing)
        let answers = scene.serverAnswers
        let language = self.language
        let controller = MainWindowController(frameName: nil, present: { _ in }, setPolicy: { _ in }) {
            AnyView(coordinator.mainWindowContent(checkServer: { _ in answers }, fixing: fixing)
                .environment(\.locale, Locale(identifier: language)).environment(\.stillPictures, true)
                .environment(\.controlActiveState, .key).defaultAppStorage(defaults))
        }
        controller.show()
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(scene.size)
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        frame.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: outputDir.appendingPathComponent("\(prefix)\(scene.name).png"))
        window.close()
    }

    func testHome() throws {
        try shoot(Scene(name: "home-ready"))
        try shoot(Scene(name: "home-ready-empty", texts: []))
        try shoot(Scene(name: "home-history-off", texts: [], prepare: { app, _ in app.settings.historyEnabled = false }))
        try shoot(Scene(name: "home-paused", prepare: { app, _ in app.appState.dictationEnabled = false }))
        for (name, scene) in Self.permissionStates(home: true) { try shoot(scene("home-\(name)")) }
        for (name, model) in Self.modelStates {
            try shoot(Scene(name: "home-model-\(name)", model: model, texts: []))
        }
        try shoot(Scene(name: "home-model-space-old-files", model: Self.noSpace, oldModels: Self.oldModels, texts: []))
        try shoot(Scene(name: "home-cannot-start", cannotStart: "test"))
        try shoot(Scene(name: "home-cannot-start-trying", cannotStart: "test", prepare: { app, _ in app.startsAgain = true }))
        try shoot(Scene(name: "home-other-key", prepare: { app, _ in
            app.settings.hotkeyID = HotkeyChord(keys: [.rightCommand, .rightControl]).id
        }))
        try shoot(Scene(name: "home-updated-server", arrival: .fromOldApp, prepare: { app, _ in Self.useServer(app) }))
        let long = "สรุปประชุมเมื่อเช้า ลูกค้าอยากให้เลื่อน go-live ไปเป็นวันที่ 15 เพราะทีม QA ยังเทส regression ไม่ครบ แล้วก็ขอให้เราส่ง release note กับ checklist ให้ก่อนวันศุกร์ ส่วนเรื่อง budget เดี๋ยวคุยกันอีกทีตอน weekly sync รอบหน้า ฝากทุกคนอัปเดต status ใน Jira ด้วยนะครับ"
        try shoot(Scene(name: "home-many-texts", texts: [long, "ได้ครับ"] + Scene.texts + Scene.texts))
    }

    func testHomeServer() throws {
        try shoot(Scene(name: "home-server-not-set", prepare: { app, _ in
            Self.useServer(app, url: "")
        }))
        try shoot(Scene(name: "home-server-ready", prepare: { app, _ in Self.useServer(app) }))
        try shoot(Scene(name: "home-server-unreachable", serverAnswers: false, prepare: { app, _ in Self.useServer(app) }))
    }

    func testFixAWord() throws {
        let heard = "พรุ่งนี้ประชุมกับทีมกราฟาน่าตอนบ่ายสอง", right = "พรุ่งนี้ประชุมกับทีม Grafana ตอนบ่ายสอง"
        let texts = [heard] + Scene.texts
        func begin(_ app: AppDelegate, _ fixing: FixingModel, _ draft: String) -> TranscriptLog.Entry {
            let entry = app.appState.transcripts.entries[0]
            fixing.begin(entry)
            fixing.draft = draft
            return entry
        }
        try shoot(Scene(name: "home-fix-editing", texts: texts, prepare: { app, fixing in _ = begin(app, fixing, right) }))
        try shoot(Scene(name: "home-fix-learned", texts: texts, prepare: { app, fixing in
            fixing.save(begin(app, fixing, right), appState: app.appState, settings: app.settings)
        }))
        try shoot(Scene(name: "home-fix-nothing-new", texts: texts, prepare: { app, fixing in
            fixing.save(begin(app, fixing, heard.replacingOccurrences(of: "บ่ายสอง", with: "บ่ายสาม")),
                        appState: app.appState, settings: app.settings)
        }))
    }

    func testFirstRun() throws {
        for (name, scene) in Self.permissionStates(home: false) { try shoot(scene("first-1-\(name)")) }
        for (name, model) in Self.modelStates {
            try shoot(Scene(name: "first-2-model-\(name)", arrival: .fresh, model: model, texts: []))
        }
        try shoot(Scene(name: "first-2-model-space-old-files", arrival: .fromOldApp, model: Self.noSpace,
                        oldModels: Self.oldModels, texts: []))
        try shoot(Scene(name: "first-2-server-empty", arrival: .fresh, model: .missing, texts: [],
                        prepare: { app, _ in app.firstRun.choosesServer = true }))
        try shoot(Scene(name: "first-2-server", arrival: .fresh, model: .missing, texts: [], prepare: { app, _ in
            app.firstRun.choosesServer = true
            Self.useServer(app)
        }))
        try shoot(Scene(name: "first-3-sentence", arrival: .started, texts: []))
        try shoot(Scene(name: "first-3-sentence-nothing", arrival: .started, texts: [], prepare: { app, _ in
            app.firstRun.beginSentence(dictations: 0)
            app.firstRun.dictationEnded(dictations: 0)
            app.firstRun.dictationEnded(dictations: 0)
        }))
        try shoot(Scene(name: "first-3-sentence-spoken", arrival: .started, texts: [], prepare: Self.speak))
        // Spoken into another app: this page is done as well.
        try shoot(Scene(name: "first-3-sentence-elsewhere", arrival: .started, texts: [], prepare: { app, fixing in
            Self.speak(app, fixing)
            app.firstRun.sentence = ""
        }))
        try shoot(Scene(name: "first-3-cannot-start", arrival: .started, cannotStart: "test", texts: []))
        try shoot(Scene(name: "first-3-cannot-start-trying", arrival: .started, cannotStart: "test", texts: [],
                        prepare: { app, _ in app.startsAgain = true }))
        try shoot(Scene(name: "first-3-paused", arrival: .started, texts: [],
                        prepare: { app, _ in app.appState.dictationEnabled = false }))
        try shoot(Scene(name: "home-first-time", arrival: .started, texts: ["เดี๋ยว forward email ให้"],
                        prepare: { app, _ in app.firstRun.finish() }))
        // From the old app: only the download, and one line on what changed.
        try shoot(Scene(name: "first-old-app-model", arrival: .fromOldApp, model: .missing, texts: []))
        try shoot(Scene(name: "first-old-app-both", arrival: .fromOldApp, granted: [.microphone, .inputMonitoring],
                        model: .missing, texts: []))
    }

    /// The smallest window, and the largest text, where things get cut off.
    func testSmallWindowAndLargeText() throws {
        let small = MainWindowController.minimumSize
        for (suffix, scale) in [("small", 1.0), ("small-large-text", TextScale.steps.last!)] {
            try shoot(Scene(name: "\(suffix)-home-ready", size: small, textScale: scale))
            for home in [true, false] {
                for (name, scene) in Self.permissionStates(home: home) {
                    var scene = scene("\(suffix)-\(home ? "home" : "first-1")-\(name)")
                    (scene.size, scene.textScale) = (small, scale)
                    try shoot(scene)
                }
            }
            for state in Self.modelStates where ["downloading", "paused", "verifying"].contains(state.name) {
                try shoot(Scene(name: "\(suffix)-home-model-\(state.name)", size: small, textScale: scale, model: state.state,
                                texts: []))
                try shoot(Scene(name: "\(suffix)-first-2-model-\(state.name)", size: small, textScale: scale, arrival: .fresh,
                                model: state.state, texts: []))
            }
            try shoot(Scene(name: "\(suffix)-home-model-space", size: small, textScale: scale,
                            model: Self.noSpace, oldModels: Self.oldModels))
            try shoot(Scene(name: "\(suffix)-first-2-model-space", size: small, textScale: scale, arrival: .fromOldApp,
                            model: Self.noSpace, oldModels: Self.oldModels, texts: []))
            try shoot(Scene(name: "\(suffix)-first-2-server-empty", size: small, textScale: scale, arrival: .fresh,
                            model: .missing, texts: [], prepare: { app, _ in app.firstRun.choosesServer = true }))
            try shoot(Scene(name: "\(suffix)-home-server-unreachable", size: small, textScale: scale,
                            serverAnswers: false, prepare: { app, _ in Self.useServer(app) }))
            try shoot(Scene(name: "\(suffix)-home-fix-editing", size: small, textScale: scale, prepare: { app, fixing in
                fixing.begin(app.appState.transcripts.entries[0])
            }))
            try shoot(Scene(name: "\(suffix)-first-3-sentence", size: small, textScale: scale, arrival: .started, texts: []))
            try shoot(Scene(name: "\(suffix)-first-3-sentence-spoken", size: small, textScale: scale, arrival: .started,
                            texts: [], prepare: Self.speak))
            try shoot(Scene(name: "\(suffix)-first-2-model-missing", size: small, textScale: scale, arrival: .fresh,
                            model: .missing, texts: []))
            try shoot(Scene(name: "\(suffix)-home-first-time", size: small, textScale: scale, arrival: .started,
                            texts: [], prepare: { app, _ in app.firstRun.finish() }))
            try shoot(Scene(name: "\(suffix)-first-3-cannot-start", size: small, textScale: scale, arrival: .started,
                            cannotStart: "test", texts: []))
            try shoot(Scene(name: "\(suffix)-home-cannot-start", size: small, textScale: scale, cannotStart: "test"))
            for page in MainPage.allCases where page != .home {
                try shoot(Scene(name: "\(suffix)-page-\(page.rawValue)", page: page, size: small, textScale: scale,
                                prepare: Self.addWords))
            }
        }
        try shoot(Scene(name: "large-text-home-ready", textScale: TextScale.steps.last!))
    }

    /// Every state of the permissions, in the first run or on Home.
    private static func permissionStates(home: Bool) -> [(name: String, scene: (String) -> Scene)] {
        func state(_ missing: [PermissionKind], asked: Set<PermissionKind> = [], denied: Bool = false,
                   reopening: Bool = false) -> (String) -> Scene {
            { Scene(name: $0, arrival: home ? .known : .fresh, granted: Set(PermissionKind.allCases).subtracting(missing), asked: asked,
                    microphoneDenied: denied, reopening: reopening, model: home ? .ready : .missing, texts: home ? Scene.texts : []) }
        }
        let after: [PermissionKind] = home ? [] : [.accessibility, .inputMonitoring]
        let last: [PermissionKind] = home ? [] : [.inputMonitoring]
        return [("permissions", state(PermissionKind.allCases)),
                ("microphone-asked", state([.microphone] + after, asked: [.microphone])),
                ("microphone-denied", state([.microphone] + after, asked: [.microphone], denied: true)),
                ("accessibility", state([.accessibility] + last)),
                ("accessibility-asked", state([.accessibility] + last, asked: [.accessibility])),
                ("input-monitoring", state([.inputMonitoring])),
                ("input-monitoring-asked", state([.inputMonitoring], asked: [.inputMonitoring])),
                ("reopening", state([], reopening: true))]
    }

    /// The party when the download has ended, at its height.
    func testParty() throws {
        try render(Confetti(time: 1.3), size: CGSize(width: 604, height: 532), name: "party")
    }

    /// The other pages inside the window.
    func testOtherPages() throws {
        for page in MainPage.allCases where page != .home {
            try shoot(Scene(name: "page-\(page.rawValue)", page: page, prepare: Self.addWords))
        }
    }

    /// The first sentence has arrived.
    private static func speak(_ app: AppDelegate, _: FixingModel) {
        app.firstRun.beginSentence(dictations: 0)
        app.firstRun.sentence = "เดี๋ยว forward email ให้"
        app.appState.lastDictation = LastDictationStats(chars: 24, sttSeconds: 0.2, cleanupSeconds: 0.2)
    }

    private static func addWords(_ app: AppDelegate, _: FixingModel) {
        _ = app.settings.addDictionaryEntry(word: "Grafana", correction: "กราฟาน่า")
        _ = app.settings.addDictionaryEntry(word: "Kubernetes", correction: nil)
        _ = app.settings.proposeAutoLearnCandidates(
            [AutoLearnCandidate(word: "Slack", correction: "สแล็ก", reason: AutoLearnCandidate.reasonUndoRedictate)],
            explicit: true)
    }

    private static let modelStates: [(name: String, state: ModelStoreState)] = [
        ("missing", .missing), ("downloading", .downloading(received: 2_345_000_000, total: total)),
        ("paused", .paused(received: 2_345_000_000, total: total)), ("verifying", .verifying),
        ("offline", .failed(.offline)), ("server", .failed(.server(503))),
        ("space", .failed(.notEnoughSpace(needed: total, free: 1_250_000_000))),
        ("damaged", .failed(.damaged)), ("cannot-write", .failed(.cannotWrite)),
    ]

    private static func useServer(_ app: AppDelegate, url: String = "https://oliv.example.com") {
        app.settings.olivAPIEnabled = true
        app.settings.olivAPIURL = url
        app.settings.olivAPIKey = "oliv_test_key"
        app.settings.engineID = OLIVSettings.Engine.olivAPI.id
    }

    // MARK: Report, menu, pill

    func testResultReport() throws {
        var details = TranscriptLog.Details(raw: "ประชุม กับ ทีม กราฟาน่า พรุ่งนี้ บ่าย สอง", engineID: X1Profile.turboID,
                                            cleanup: true)
        details.llmRan = true
        details.gateReason = "dict-hit"
        details.guardrailFlag = "ok"
        details.sttSeconds = 0.6
        details.cleanupSeconds = 0.4
        details.audioSeconds = 3.2
        let entry = TranscriptLog.Entry(text: "ประชุมกับทีม Grafana พรุ่งนี้บ่ายสอง", details: details)
        let report = ResultReport.mac(entry: entry, appVersion: "0.3.0", build: "23", macOSVersion: "Version 26.1")
        let draft = ResultReportDraft(report: report, open: { _ in XCTFail("nothing opens from a render") })
        draft.meant = "ประชุมกับทีม Grafana พรุ่งนี้บ่ายสองโมง"
        try renderReport(draft, name: "report-preview")
        // Long text: the cut note appears.
        draft.typed = String(repeating: "ข้อความยาวมาก ", count: 600)
        try renderReport(draft, name: "report-preview-truncated")
        // A Command mode edit: selection, instruction and result, each labelled.
        details.raw = "ทำ ให้ สุภาพ ขึ้น"
        details.voiceEdit = TranscriptLog.VoiceEdit(
            mode: .command, heard: "ทำให้สุภาพขึ้น", selection: "ส่งไฟล์ deck มาด่วนเลย ลูกค้าจะเอาบ่ายนี้",
            applied: true, flag: "ok")
        let edit = TranscriptLog.Entry(text: "รบกวนช่วยส่งไฟล์ deck มาให้หน่อยนะครับ ลูกค้าต้องการภายในบ่ายนี้ครับ",
                                       details: details)
        let command = ResultReportDraft(
            report: ResultReport.mac(entry: edit, appVersion: "0.3.0", build: "23", macOSVersion: "Version 26.1"),
            open: { _ in XCTFail("nothing opens from a render") })
        try renderReport(command, name: "report-preview-command")
    }

    /// As large as its window, which takes the size the view asks for.
    private func renderReport(_ draft: ResultReportDraft, name: String) throws {
        let view = ResultReportView(draft: draft, onClose: {})
        try render(view, size: NSHostingController(rootView: view).view.fittingSize, name: name)
    }

    func testMenu() throws {
        // The real menu is an NSMenu that only exists while the app runs; this
        // lays out the same items, from the same strings, the way the menu shows them.
        let size = CGSize(width: 300, height: 250)
        try render(MenuPreview(status: .idle, state: .ready), size: size, name: "menu")
        try render(MenuPreview(status: .recording, state: .ready), size: size, name: "menu-listening")
        try render(MenuPreview(status: .idle, state: .paused, listening: false), size: size, name: "menu-paused")
        try render(MenuPreview(status: .idle, state: .permission(.accessibility), hasText: false), size: size,
                   name: "menu-permission")
        try render(MenuPreview(status: .idle, state: .cannotStart), size: size, name: "menu-cannot-start")
        try render(MenuPreview(status: .idle, state: .ready, kept: 2), size: CGSize(width: 300, height: 290),
                   name: "menu-recordings-kept")
        try render(MenuPreview(status: .idle, state: .model(.downloading(received: 2_345_000_000, total: Self.total)),
                               hasText: false), size: size, name: "menu-downloading")
    }

    /// The HUD's fixed canvas (room for the grown live-preview pill and its
    /// shadow) plus the 10 pt padding the renders add.
    private static let hudSize = CGSize(width: HUDLayout.canvas.width + 20, height: HUDLayout.canvas.height + 20)

    func testRecordingHUD() throws {
        let model = HUDModel()
        for i in 0..<HUDModel.barCount { model.push(level: Float(abs(sin(Double(i) / 3))) * 0.8) }
        let size = Self.hudSize
        for phase in [HUDPhase.warming, .recording, .processing] {
            model.phase = phase
            try render(RecordingHUDView(model: model).padding(10), size: size, name: "hud-\(phase)")
        }
        // Speaking Thai and typing English says so.
        model.mode = .translate
        for phase in [HUDPhase.recording, .processing] {
            model.phase = phase
            try render(RecordingHUDView(model: model).padding(10), size: size, name: "hud-translate-\(phase)")
        }
        model.mode = .dictate
        model.phase = .recording
        for (name, line) in [
            ("start", LivePreviewLine(settled: "", tentative: "เดี๋ยว")),
            ("words", LivePreviewLine(settled: "เดี๋ยว forward email", tentative: " ให้ แล้วใส่ไว้ใน")),
            ("long", LivePreviewLine(settled: "พรุ่งนี้เช้าเก้าโมงประชุมทีมที่ห้องใหญ่ ช่วยเตรียมสไลด์เรื่องงบไตรมาสสี่",
                                     tentative: " ด้วยนะครับ แล้วก็ฝากดู")),
        ] {
            model.preview = LivePreview.tail(line)
            try render(RecordingHUDView(model: model).padding(10), size: size, name: "hud-live-\(name)")
        }
        model.preview = LivePreviewLine(settled: "", tentative: "")
        model.reduceMotion = true
        for phase in [HUDPhase.recording, .processing] {
            model.phase = phase
            try render(RecordingHUDView(model: model).padding(10), size: size, name: "hud-reduce-motion-\(phase)")
        }
        model.reduceMotion = false
        // What happened, and what to do next.
        let problems: [(String, HUDNotice?)] = [
            ("copied", .textCopied), ("mic-not-ready", .micNotReady), ("mic-failed", .micFailed), ("nothing-heard", .nothingHeard),
            ("not-transcribed", .notTranscribed(nil)), ("server", .notTranscribed(OLIVAPIError.http(403).errorDescription)),
            ("cut-off", .cutOff(minutes: 10)),
            ("downloading", HomeState.model(.downloading(received: 2_345_000_000, total: Self.total)).pressNotice(total: Self.total)),
            ("no-model", HomeState.model(.missing).pressNotice(total: Self.total)),
            ("no-space", HomeState.model(.failed(.notEnoughSpace(needed: 1, free: 0))).pressNotice(total: Self.total)),
            ("no-microphone", HomeState.permission(.microphone).pressNotice(total: Self.total)),
            ("no-server", HomeState.serverNotSet.pressNotice(total: Self.total)),
            ("cannot-start", HomeState.cannotStart.pressNotice(total: Self.total)),
        ]
        model.phase = .notice
        for (name, notice) in problems {
            model.notice = try XCTUnwrap(notice)
            try render(RecordingHUDView(model: model).padding(10), size: size, name: "hud-problem-\(name)")
        }
        let notices: [(String, String)] = [
            ("translate-off-here", String(localized: "This app gets your exact words, so nothing was translated")),
            ("translate-failed", String(localized: "Couldn’t translate this time, so OLIV typed what you said")),
            ("translate-unsure", String(localized: "OLIV wasn’t sure of the English, so it typed what you said")),
            ("suggestion", DictationController.suggestionNotice(
                AutoLearnCandidate(word: "Grafana", correction: "กราฟาน่า", reason: AutoLearnCandidate.reasonUndoRedictate))),
            ("copied", String(localized: "Copied. Press ⌘V to paste")),
        ]
        for (name, text) in notices {
            model.notice = HUDNotice(text: text, symbol: "exclamationmark.triangle.fill")
            try render(RecordingHUDView(model: model).padding(10), size: size, name: "hud-notice-\(name)")
        }
    }

    /// What the README's images are made of: the HUD in each mode, frame by
    /// frame (a made-up speech level, no microphone), with live-preview text,
    /// its processing and notice states with the symbols the app uses, and a
    /// report for the current version.
    func testReadmeArt() throws {
        let model = HUDModel()
        let size = Self.hudSize
        // A speech-like level: syllable bursts under a slower phrase envelope.
        func level(_ n: Int) -> Float {
            let t = Double(n) / 30
            let phrase = 0.55 + 0.45 * sin(t * 1.7)
            let syllable = max(0, sin(t * 11.0) * 0.8 + sin(t * 23.0 + 1) * 0.35)
            return Float(min(1, max(0.04, phrase * syllable)))
        }
        let modes: [(String, DictationMode)] = [("dictate", .dictate), ("command", .command), ("translate", .translate)]
        for (name, mode) in modes {
            model.mode = mode
            model.resetHistory()
            model.phase = .recording
            var n = 0
            for _ in 0..<HUDModel.barCount { model.push(level: 0.03) }
            for frame in 0..<36 {
                for _ in 0..<3 { model.push(level: level(n)); n += 1 }
                try render(RecordingHUDView(model: model).padding(10), size: size,
                           name: "readme-hud-\(name)-rec-\(String(format: "%02d", frame))", transparent: true)
            }
            model.phase = .processing
            for frame in 0..<6 {
                try render(RecordingHUDView(model: model).padding(10), size: size,
                           name: "readme-hud-\(name)-proc-\(frame)", transparent: true)
            }
        }
        // Live preview: each line is what the pill is given, from when it is
        // given: the words two previews in a row agreed on, then the newest
        // guess.
        let previews: [(at: Double, line: LivePreviewLine)] = [
            (0.85, LivePreviewLine(settled: "", tentative: "เดี๋ยวผม")),
            (1.46, LivePreviewLine(settled: "เดี๋ยวผม", tentative: " forward อีกที")),
            (2.12, LivePreviewLine(settled: "เดี๋ยวผม forward", tentative: " email นัดใหม่")),
            (2.79, LivePreviewLine(settled: "เดี๋ยวผม forward email", tentative: " นัดหมายให้ใส่ไว้ใน")),
            (3.46, LivePreviewLine(settled: "เดี๋ยวผม forward email นัดหมายให้ใส่ไว้ใน", tentative: "คาเลนดาร์ด้วยนะ")),
            (4.06, LivePreviewLine(settled: "เดี๋ยวผม forward email นัดหมายให้ใส่ไว้ในคาเลนดาร์ด้วยนะ", tentative: "")),
        ]
        model.mode = .dictate
        model.resetHistory()
        model.phase = .recording
        var n = 0
        for _ in 0..<HUDModel.barCount { model.push(level: 0.03) }
        for frame in 0..<56 {   // 12.5 frames a second
            let t = Double(frame) / 12.5
            for _ in 0..<3 { model.push(level: level(n)); n += 1 }
            if let line = previews.last(where: { $0.at <= t })?.line { model.preview = LivePreview.tail(line) }
            try render(RecordingHUDView(model: model).padding(10), size: size,
                       name: "readme-hud-live-rec-\(String(format: "%02d", frame))", transparent: true)
        }
        model.previewText = ""
        model.phase = .processing
        for frame in 0..<6 {
            try render(RecordingHUDView(model: model).padding(10), size: size,
                       name: "readme-hud-live-proc-\(frame)", transparent: true)
        }

        // The wrong-result preview, filled from a real result of a public clip.
        var details = TranscriptLog.Details(raw: "เก็บเวคเทอร์ไว้ในพายโคน แล้วต่อกับแหล่งเชนทำแร็ก",
                                            engineID: X1Profile.turboID, cleanup: true)
        details.llmRan = true
        details.gateReason = "suspect-tokens+loan-compound"
        details.guardrailFlag = "ok"
        details.sttSeconds = 0.548
        details.cleanupSeconds = 0.513
        details.audioSeconds = 4.6
        let typed = "เก็บ vector ไว้ใน PyTorch แล้วต่อกับแหล่ง chain ทำ rack"
        let entry = TranscriptLog.Entry(text: typed, details: details)
        let report = ResultReport.mac(entry: entry, appVersion: "0.3.0", build: "23",
                                      macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString)
        let draft = ResultReportDraft(report: report, open: { _ in XCTFail("nothing opens from a render") })
        draft.meant = "เก็บ vector ไว้ใน Pinecone แล้วต่อกับ LangChain ทำ RAG"
        try renderReport(draft, name: "readme-report-preview")
    }
}

/// The menu's items (MenuContentView), drawn like a menu.
private struct MenuPreview: View {
    let status: DictationStatus
    let state: HomeState
    var listening = true
    var hasText = true
    var kept = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            item(Text(verbatim: MenuContentView.statusLine(status, state, key: .default)), dimmed: true)
            Divider().padding(.vertical, 5)
            if kept > 0 {
                item(Text("Try Again (\(kept) recordings kept)"))
                item(Text("Delete Kept Recordings"))
            }
            item(Text("Open OLIV"))
            item(Text("Copy last text"), dimmed: !hasText)
            item(Text(listening ? "Pause listening" : "Start listening"))
            Divider().padding(.vertical, 5)
            item(Text("Check for Updates…"))
            item(Text("Quit OLIV"), trailing: "⌘Q")
        }
        .font(.system(size: 13))
        .padding(.vertical, 6)
        .frame(width: 270, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))
        .padding(10)
    }

    private func item<Content: View>(_ content: Content, dimmed: Bool = false, trailing: String? = nil) -> some View {
        HStack(spacing: 6) {
            content.foregroundStyle(dimmed ? .secondary : .primary)
            Spacer(minLength: 12)
            if let trailing { Text(trailing).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 14).padding(.vertical, 3)
    }
}
