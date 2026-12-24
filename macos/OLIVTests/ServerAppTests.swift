import AppKit
import SwiftUI
import XCTest
@testable import OLIV

/// The whole app with a server as the place: the settings 0.2.2 left behind,
/// the coordinator, the controller, the word list and the network. Only the
/// microphone, the key and the paste are stand-ins. No window, no pill.
@MainActor
final class ServerAppTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var keychain: InMemoryKeychain!
    private var pasteboard: NSPasteboard!
    private var said: [String] = []
    private var pasted = 0

    override func setUp() async throws {
        suite = "oliv.server.app.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        keychain = InMemoryKeychain()
        pasteboard = NSPasteboard(name: NSPasteboard.Name(suite))
        said = []
        pasted = 0
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        pasteboard.releaseGlobally()
    }

    /// What 0.2.2 leaves behind when an OLIV API server is in use.
    private func saveAsVersion022(url: String, key: String) {
        defaults.set("oliv-api", forKey: "oliv.engine")
        defaults.set(true, forKey: "oliv.api.enabled")
        defaults.set(url, forKey: "oliv.api.url")
        defaults.set(120, forKey: "oliv.api.timeout")
        keychain.set(key, forAccount: "oliv-api-key")
    }

    private func app(model: ModelStoreState = .missing) -> AppDelegate {
        let samples = [Float](repeating: 0.05, count: 16_000)
        let app = AppDelegate(
            launch: LaunchHistory(defaults: defaults, version: "0.3.0"),
            settings: OLIVSettings(defaults: defaults, keychain: keychain),
            voiceEditSettings: VoiceEditSettings(defaults: defaults),
            permissions: PermissionsModel(microphone: .granted, inputMonitoring: .granted, accessibility: .granted),
            store: ModelStore(state: model), dictionarySync: DictionarySync(defaults: defaults)
        ) { state in
            let worker = CaptureWorker(start: { _, _ in }, stop: {
                var stats = AudioCapture.CaptureStats()
                stats.deviceLive = true
                return CapturedAudio(samples: samples, stats: stats)
            }, close: {}, isDeviceLive: { true })
            let injector = TextInjector(pasteboard: self.pasteboard)
            injector.postAccessCheck = { true }
            injector.secureInputCheck = { false }
            injector.cmdVPoster = { DispatchQueue.main.async { self.pasted += 1 }; return true }
            let controller = DictationController(appState: state, injector: injector, captureWorker: worker)
            controller.startTap = { _ in }
            controller.frontmostBundleID = { "com.apple.notes" }
            controller.server = ServerLink(defaults: self.defaults)
            controller.kept = KeptRecordings()
            controller.cleanupModelReady = { false }
            controller.thisMacReady = { false }
            return controller
        }
        app.controller.hud = nil
        app.controller.noticeObserver = { [weak self] in self?.said.append($0) }
        app.controller.start()
        app.dictionarySync.attach(to: app.settings)
        return app
    }

    private func dictate(_ app: AppDelegate, _ shortcut: HoldShortcut = .pushToTalk) async throws {
        app.controller.handlePress(shortcut)
        try await settle(0.1)
        app.controller.handleRelease(shortcut)
        try await untilIdle(app)
    }

    private func untilIdle(_ app: AppDelegate) async throws {
        for _ in 0..<1000 where app.appState.status != .idle { try await settle(0.02) }
        XCTAssertEqual(app.appState.status, .idle)
        try await settle(0.05)
    }

    private func settle(_ seconds: TimeInterval = 0.4) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Whoever dictated through a server in 0.2.2 opens the new app and speaks.
    func testGoingOnFrom022WithoutSettingAnythingUp() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today(final: "ข้อความจากเซิร์ฟเวอร์"))
        saveAsVersion022(url: server.url, key: "synthetic-key")
        let app = app()
        XCTAssertEqual(app.homeState, .ready, "no model, no download, no setup")
        try await dictate(app)
        XCTAssertEqual(said, [])
        XCTAssertEqual(pasted, 1)
        XCTAssertEqual(app.appState.transcripts.entries.map(\.text), ["ข้อความจากเซิร์ฟเวอร์"])
        XCTAssertEqual(Set(server.requests.map(\.path)), ["/v1/dictionary", "/v1/dictate"])
    }

    /// First run, "Use a server instead", drawn from the real window without
    /// being put on screen. Until a test passed nothing changes place: the card
    /// says so, and whoever quits here is not left with a server that isn't.
    func testFirstRunStaysOnThisMacUntilTheServerIsTested() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        // A server from 0.2.2 that was set up but not in use.
        saveAsVersion022(url: server.url, key: "synthetic-key")
        defaults.set("typhoon-turbo-mlx", forKey: "oliv.engine")
        defaults.set("old", forKey: LaunchHistory.firstRunKey)
        let app = app()
        XCTAssertEqual(app.firstRun.steps, [.model])
        app.settings.addDictionaryEntry(word: "ปัณณวิชญ์", correction: nil)
        let window = MainWindowController(frameName: nil, present: { _ in }, setPolicy: { _ in }) {
            AnyView(app.mainWindowContent(checkServer: { _ in true }).defaultAppStorage(self.defaults))
        }
        window.show()
        defer { window.window?.close() }
        app.firstRun.choosesServer = true
        window.window?.contentView?.superview?.layoutSubtreeIfNeeded()
        try await settle(DictionarySync.editDelay + 0.6)
        XCTAssertEqual(app.settings.place, .thisMac)
        XCTAssertEqual(server.requests.map(\.path), [], "nothing left the Mac")

        // Testing it is what puts it to use.
        let form = ServerForm()
        form.load(app.settings)
        form.choose(.server, app.settings)
        form.testAndUse(app.settings)
        for _ in 0..<100 where form.state == .testing { try await settle(0.05) }
        guard case .passed = form.state else { return XCTFail("\(form.state)") }
        XCTAssertEqual(app.settings.place, .server)
        app.firstRun.confirmServer()
        XCTAssertNil(app.firstRun.current(permissionsGranted: true, place: app.settings.place, modelReady: false))
        XCTAssertEqual(app.homeState, .ready)
    }

    /// Home asks whether the server is there. An address that swallows
    /// everything must not leave "Ready" standing for more than a minute.
    func testHomeSoonKnowsThatNobodyAnswers() async throws {
        let gone = try OLIVAPIConfiguration(url: "http://10.255.255.1", apiKey: "synthetic-key")
        let start = Date()
        let answers = await ServerReach.answers(gone)
        print("nobody answers: \(answers) after \(Date().timeIntervalSince(start)) s")
        XCTAssertFalse(answers)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    /// The contract's own mock server (server/contract-tests/mock_server.py)
    /// with a switch for its errors. `OLIV_CONTRACT_MOCKS` lists directories
    /// with a file `port`; what is in the file `code` is answered.
    func testAgainstTheContractsMockServer() async throws {
        guard let mocks = ProcessInfo.processInfo.environment["OLIV_CONTRACT_MOCKS"], !mocks.isEmpty else {
            throw XCTSkip("OLIV_CONTRACT_MOCKS not set")
        }
        for mock in mocks.split(separator: ",").map({ URL(fileURLWithPath: String($0)) }) {
            let port = try String(contentsOf: mock.appendingPathComponent("port"), encoding: .utf8)
            print("== \(mock.lastPathComponent)")
            try await check(mock, url: "http://127.0.0.1:\(port)")
        }
    }

    private func check(_ mock: URL, url: String) async throws {
        try await setUp()
        let files = FileManager.default
        func set(_ name: String, _ value: String?) throws {
            let file = mock.appendingPathComponent(name)
            if let value { try value.write(to: file, atomically: true, encoding: .utf8) } else { try? files.removeItem(at: file) }
        }
        func log() throws -> [String] {
            (try? String(contentsOf: mock.appendingPathComponent("log"), encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        }
        for name in ["code", "delay", "down", "log"] { try set(name, nil) }
        defer { for name in ["code", "delay", "down"] { try? set(name, nil) } }
        let expected = "ฝากรีวิว pull request ใน GitHub ให้หน่อยนะครับ"

        // From 0.2.2 to a text at the cursor.
        saveAsVersion022(url: url, key: "mock-key")
        let app = app()
        XCTAssertEqual(app.homeState, .ready)
        let answers = await ServerReach.answers(try XCTUnwrap(app.settings.serverInUse))
        XCTAssertTrue(answers)
        try await dictate(app)
        XCTAssertEqual(app.appState.transcripts.entries.map(\.text), [expected])
        XCTAssertEqual(pasted, 1)
        XCTAssertEqual(said, [])

        // The word list goes there and comes back.
        app.settings.addDictionaryEntry(word: "ปัณณวิชญ์", correction: nil)
        try await settle(DictionarySync.editDelay + 0.5)
        guard case .synced = app.dictionarySync.status else { return XCTFail("\(app.dictionarySync.status)") }
        try await dictate(app)
        XCTAssertEqual(pasted, 2)

        // Voice commands: the model on this Mac is not there.
        try await dictate(app, .command)
        XCTAssertEqual(said.popLast(), VoiceEditRunner.needsModel.text)

        // Every error of the contract, by its own status, code and Retry-After.
        for code in ["invalid_request", "unauthorized", "forbidden", "not_found", "upload_timeout", "payload_too_large",
                     "unsupported_media_type", "rate_limited", "internal_error", "inference_failed", "unavailable",
                     "model_loading", "processing_timeout"] {
            defaults.removeObject(forKey: OLIVAPIRequestState.deadlineKey)
            try set("code", code + " /v1/dictate")
            let before = (try log().count, pasted)
            try await dictate(app)
            let sent = try log().dropFirst(before.0).filter { $0.contains("/v1/dictate") }
            XCTAssertEqual(sent.count, 1, "\(code): sent once")
            XCTAssertEqual(pasted, before.1, code)
            XCTAssertEqual(app.controller.kept.items.count, 1, code)
            XCTAssertEqual(app.homeState, .ready, code)
            print("\(code): \(said.last ?? "-")")
            try set("code", nil)
            defaults.removeObject(forKey: OLIVAPIRequestState.deadlineKey)
            app.controller.kept.retry()
            try await untilIdle(app)
            XCTAssertEqual(app.controller.kept.items.count, 0, code)
            XCTAssertEqual(pasteboard.string(forType: .string), expected, code)
            XCTAssertEqual(said.last, HUDNotice.textCopied.text, code)
        }

        // Gone in the middle, then back.
        try set("down", "")
        try await dictate(app)
        print("connection dropped: \(said.last ?? "-")")
        XCTAssertEqual(app.controller.kept.items.count, 1)
        let away = await ServerReach.answers(try XCTUnwrap(app.settings.serverInUse))
        XCTAssertFalse(away)
        try set("down", nil)
        app.controller.kept.retry()
        try await untilIdle(app)
        XCTAssertEqual(app.controller.kept.items.count, 0)

        // The card: what each key and address is told. The server in use stays.
        for (address, key) in [(url, "mock-key"), (url, "mock-dictate-only"), (url, "no-such-key"), (url + "/v1/dictate", "mock-key"),
                               ("http://127.0.0.1:9", "mock-key")] {
            let result = await ServerCheck().run(address: ServerAddress.clean(address), key: key)
            switch result {
            case .success(let report): print("test \(key): ok, key checked \(report.keyChecked), \(Int(report.maxSeconds)) s")
            case .failure(let problem): print("test \(key): \(problem.what) | \(problem.next ?? "-")")
            }
        }

        // A key that runs out of its quota in the middle of the day.
        app.settings.useServer(url: url, key: "mock-two-a-minute")
        defaults.removeObject(forKey: OLIVAPIRequestState.deadlineKey)
        for _ in 0..<3 { try await dictate(app) }
        print("over the quota: \(said.last ?? "-")")
        XCTAssertEqual(app.controller.kept.items.count, 1)
        app.controller.kept.removeAll()

        // Back to this Mac: nothing goes out any more, whatever happens here.
        app.settings.place = .thisMac
        try await settle()
        let quiet = try log().count
        app.settings.addDictionaryEntry(word: "Grafana", correction: nil)
        try await dictate(app)
        app.dictionarySync.refresh()
        try await settle(DictionarySync.editDelay + 0.5)
        XCTAssertEqual(try log().count, quiet)
        XCTAssertEqual(app.homeState, .model(.missing))
        print("this Mac, no model: \(said.last ?? "-")")

        // Which requests were made, and which fields they had.
        for line in Set(try log()).sorted() { print("LOG \(line)") }
    }
}
