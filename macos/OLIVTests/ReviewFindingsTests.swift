// What an independent review of 0.3.0 found, one test for each: all of them
// failed before the fix.
// Offscreen, throwaway defaults, loopback server, no real worker or model.

import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import OLIV

@MainActor
final class ReviewFindingsTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var keychain: InMemoryKeychain!
    private let samples = [Float](repeating: 0.05, count: 16_000)

    override func setUp() async throws {
        suite = "oliv.review.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        keychain = InMemoryKeychain()
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func turn(_ seconds: TimeInterval = 0.4) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// The app someone from 0.2.2 sees, with its window built but not shown.
    private func app(model: ModelStoreState = .missing) -> (AppDelegate, MainWindowController) {
        defaults.set("old", forKey: LaunchHistory.firstRunKey)
        let coordinator = AppDelegate(
            launch: LaunchHistory(defaults: defaults, version: "0.3.0"),
            settings: OLIVSettings(defaults: defaults, keychain: keychain),
            voiceEditSettings: VoiceEditSettings(defaults: defaults),
            permissions: PermissionsModel(microphone: .granted, inputMonitoring: .granted, accessibility: .granted),
            store: ModelStore(state: model))
        coordinator.settings.onChange = nil   // no live tap, no worker
        coordinator.voiceEditSettings.onChange = nil
        let defaults = defaults!
        let window = MainWindowController(frameName: nil, present: { _ in }, setPolicy: { _ in }) {
            AnyView(coordinator.mainWindowContent(checkServer: { _ in true }).defaultAppStorage(defaults))
        }
        return (coordinator, window)
    }

    /// 0.2.2: dictated on this Mac, with a server still saved.
    private func saveAsVersion022(url: String) {
        defaults.set(X1Profile.turboID, forKey: "oliv.engine")
        defaults.set(true, forKey: "oliv.api.enabled")
        defaults.set(url, forKey: "oliv.api.url")
        keychain.set("synthetic-key", forAccount: "oliv-api-key")
    }

    // Looking at the server step is enough to change the place and send the words.
    func testLookingAtTheServerStepSendsNothing() throws {
        let server = try MockOLIVServer { _ in
            .json(200, ["ok": true, "revision": 1, "max_entries": 1000, "entries": [], "rejected": []])
        }
        saveAsVersion022(url: server.url)
        let (coordinator, window) = app()
        let settings = coordinator.settings
        settings.addDictionaryEntry(word: "ปัณณวิชญ์", correction: nil)
        let sync = DictionarySync(defaults: defaults)
        sync.attach(to: settings)
        var synced = settings.serverInUse   // as AppDelegate.applyLiveSettings does
        settings.onChange = {
            if settings.serverInUse != synced { synced = settings.serverInUse; sync.configurationChanged() }
        }
        window.show()
        turn()
        XCTAssertEqual(settings.place, .thisMac)
        XCTAssertEqual(server.requests.count, 0)

        coordinator.firstRun.choosesServer = true   // the button "Use a server instead"
        turn(2.5)
        XCTAssertEqual(settings.place, .thisMac, "nothing was tested or confirmed")
        XCTAssertEqual(server.requests.map { "\($0.method) \($0.path) \(String(data: $0.body, encoding: .utf8) ?? "")" }, [])
        window.window?.close()
    }

    // "This Mac" chosen after that turns back into the server by itself.
    func testThisMacStaysChosen() throws {
        let (coordinator, window) = app()
        let settings = coordinator.settings
        window.show()
        turn()
        coordinator.firstRun.choosesServer = true
        turn()
        settings.useServer(url: "https://oliv.example.com", key: "synthetic-key")   // the test passed
        turn()
        ServerForm().choose(.thisMac, settings)   // the row "This Mac" in the same card
        turn()
        XCTAssertEqual(settings.place, .thisMac)
        coordinator.appState.requestedPage = .voice
        turn()
        coordinator.appState.requestedPage = .home
        turn()
        XCTAssertEqual(settings.place, .thisMac, "only another page was looked at")
        XCTAssertEqual(settings.engineID, X1Profile.turboID, "where the next dictation goes")
        window.window?.close()
    }

    // A settings change waits for whatever the worker is doing.
    func testASettingsChangeDoesNotWaitForTheWorker() throws {
        let script = """
        while read -r line; do
          id=$(echo "$line" | sed 's/.*"id":\\([0-9]*\\).*/\\1/')
          sleep 2; echo "{\\"id\\":$id,\\"ok\\":true}"
        done
        """
        let client = SidecarClient(command: ["/bin/sh", "-c", script], modelEnvironment: ["A": "1"])
        defer { client.close() }
        let done = expectation(description: "loaded")
        DispatchQueue.global().async { _ = try? client.warm(cleanup: true); done.fulfill() }
        Thread.sleep(forTimeInterval: 0.3)
        let began = Date()
        XCTAssertFalse(client.setModelEnvironment(["A": "1"]), "nothing changed")
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.1, "the main thread stands still")
        wait(for: [done], timeout: 10)
    }

    // Accessibility missing hides that nothing can be typed at all.
    func testAPressThatCanNotWorkIsRefusedWithoutAccessibilityToo() {
        func notice(_ place: DictationPlace, _ model: ModelStoreState, cannotStart: Bool = false) -> HUDNotice? {
            HomeState.current(missing: [.accessibility], place: place, model: model, cannotStart: cannotStart,
                              serverHost: nil, serverSet: false, serverUnreachable: false, listening: true).pressNotice(total: 1)
        }
        XCTAssertNotNil(notice(.thisMac, .missing), "model missing")
        XCTAssertNotNil(notice(.thisMac, .paused(received: 1, total: 2)), "download paused")
        XCTAssertNotNil(notice(.thisMac, .ready, cannotStart: true), "cannot start")
        XCTAssertNotNil(notice(.server, .missing), "no server set")
    }

    // The Dock icon or the menu, while a page with something half typed is open.
    func testOpeningOLIVAgainKeepsTheOpenPage() {
        let (coordinator, window) = app()
        coordinator.mainWindow = window
        window.show()
        turn()
        XCTAssertNil(coordinator.appState.requestedPage)
        _ = coordinator.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        coordinator.showMainWindow()
        XCTAssertNil(coordinator.appState.requestedPage, "the open page would be thrown away")
        coordinator.showMainWindow(.settings)
        XCTAssertEqual(coordinator.appState.requestedPage, .settings)
        window.window?.close()
    }

    // The list to look for has the name System Settings gives it, whatever
    // language OLIV is in.
    func testPermissionsAreNamedAsMacOSNamesThem() {
        XCTAssertEqual(PermissionKind.allCases.map { $0.titleInSettings(.english) },
                       ["Microphone", "Input Monitoring", "Accessibility"])
        XCTAssertEqual(PermissionKind.allCases.map { $0.titleInSettings(.thai) },
                       ["ไมโครโฟน", "การตรวจสอบสัญญาณเข้า", "การช่วยการเข้าถึง"])
        XCTAssertTrue(PermissionKind.accessibility.titleInSettings(.current) == String(localized: "Accessibility"))
    }

    // One recording that cannot be done here stops the others.
    func testAKeptRecordingOfThisMacDoesNotBlockTheOthers() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today(final: "ส่งเมลให้ลูกค้า"))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.oliv.test.review.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let state = AppState()
        let controller = DictationController(appState: state, injector: TextInjector(pasteboard: pasteboard))
        controller.sttEngine = OLIVAPIClient.engineID
        controller.olivAPIConfiguration = try OLIVAPIConfiguration(url: server.url, apiKey: "synthetic-key")
        controller.server = ServerLink(defaults: defaults)
        controller.sidecar = SidecarClient(command: ["/no/such/worker"])   // the model was removed
        controller.kept = KeptRecordings()
        controller.kept.keep(KeptRecording(samples: samples, mode: .dictate, cleanup: true, staysOnThisMac: true))
        controller.kept.keep(KeptRecording(samples: samples, mode: .dictate, cleanup: true, staysOnThisMac: false))
        controller.retryKept()
        for _ in 0..<500 where state.status != .idle { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(controller.kept.items.map(\.staysOnThisMac), [true], "the server is there and could do the second one")
    }

    // The report after "Fix a word".
    func testTheReportSaysWhatOLIVTyped() throws {
        let state = AppState()
        state.recordTranscript("เปิด กราฟาน่า ให้หน่อย")
        let id = try XCTUnwrap(state.transcripts.entries.first?.id)
        var log = state.transcripts
        log.replaceText(of: id, with: "เปิด Grafana ให้หน่อย")
        let report = ResultReport.mac(entry: log.entries[0], appVersion: "0.3.0", build: "23", macOSVersion: "15.6")
        XCTAssertEqual(report.typed, "เปิด กราฟาน่า ให้หน่อย")
    }

    // A disk that is too full for OLIV X1 because OLIV 0.2 left 5 GB on it.
    func testTheOldModelsAreOfferedWhenTheDiskIsTooFull() {
        let store = ModelStore(state: .failed(.notEnoughSpace(needed: 4_400_000_000, free: 2_000_000_000)),
                               oldModelsBytes: 4_800_000_000)
        XCTAssertTrue(store.offersOldModelRemoval, "the message says: delete what you don’t need")
        let state = HomeState.model(store.state)
        XCTAssertEqual(state.action(total: 1, oldModels: store.oldModelsBytes)?.action, .removeOldModelsAndDownload)
        XCTAssertTrue(state.detail(total: 1, oldModels: store.oldModelsBytes)?.contains("4.8 GB") ?? false)
        XCTAssertEqual(state.action(total: 1)?.action, .download, "nothing old to remove")
    }

    // A worker that ends as soon as it is started (killed, damaged, no library).
    func testAWorkerThatDiesAtOnceIsCannotStart() {
        let client = SidecarClient(command: ["/bin/sh", "-c", "exit 1"])
        defer { client.close() }
        var told: [String?] = []
        client.onCannotStart = { told.append($0) }
        for _ in 0..<2 { XCTAssertThrowsError(try client.warm(cleanup: true)) { print("REVIEW warm: \($0)") } }
        XCTAssertFalse(told.isEmpty, "Home keeps saying Ready")
    }

    // Files of the right size and the wrong contents, nobody pressed Download.
    func testNothingIsDownloadedWithoutAsking() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oliv-review-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let new = Data(repeating: 7, count: 200_000), old = Data(repeating: 1, count: 200_000)
        let sum = SHA256.hash(data: new).map { String(format: "%02x", $0) }.joined()
        let manifest = ModelManifest(format: 1, version: "2", repo: "me/model", revision: "abc",
                                     files: [.init(path: "polisher/model.safetensors", bytes: 200_000, sha256: sum)])
        let place = root.appendingPathComponent("oliv-x1/polisher/model.safetensors")
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try old.write(to: place)
        let server = try RangeServer(["/me/model/resolve/abc/polisher/model.safetensors": new])
        defer { server.stop() }
        let store = ModelStore(folders: ModelFolders(root: root, managed: true), manifest: manifest, defaults: defaults,
                               oldModels: root, server: server.url)
        store.resumeDownload()   // what every launch does
        for _ in 0..<200 where store.state != .ready { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(server.requests.count, 0, "a download of the model started by itself; now \(store.state)")
        XCTAssertEqual(store.state, .failed(.damaged))
        store.startDownload()   // the button
        for _ in 0..<200 where store.state != .ready { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(store.state, .ready)
        XCTAssertEqual(server.requests.count, 1)
    }
}
