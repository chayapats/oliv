import AppKit
import XCTest
@testable import OLIV

/// Press, speak, release, with a server as the place: what is pasted, and what
/// becomes of the words when the server cannot be reached. A named pasteboard,
/// a mock server on the loopback, synthetic sound; no real keys or models.
@MainActor
final class ServerDictationTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var state: AppState!
    private var suite: String!
    private var client: SidecarClient?
    /// What the pill said, and how often ⌘V was pressed.
    private var said: [String] = []
    private var pasted: [Int] = []
    /// One second.
    private let samples = [Float](repeating: 0.05, count: 16_000)

    override func setUp() async throws {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("com.oliv.test.server.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("the user's clipboard", forType: .string)
        suite = "oliv.server.dictation.\(UUID().uuidString)"
    }
    override func tearDown() async throws {
        client?.close()
        pasteboard.releaseGlobally()
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// `sidecar`: the model-free worker, which hears "Hello world." in anything.
    private func controller(_ url: String, sidecar: Bool = false) throws -> DictationController {
        UserDefaults().removePersistentDomain(forName: suite)
        said = []
        pasted = []
        let samples = samples
        let worker = CaptureWorker(start: { _, _ in }, stop: {
            var stats = AudioCapture.CaptureStats()
            stats.deviceLive = true
            return CapturedAudio(samples: samples, stats: stats)
        }, close: {}, isDeviceLive: { true })
        let injector = TextInjector(pasteboard: pasteboard)
        injector.postAccessCheck = { true }
        injector.secureInputCheck = { false }
        injector.cmdVPoster = { [weak self] in
            DispatchQueue.main.async { self?.pasted.append(1) }
            return true
        }
        state = AppState()
        let controller = DictationController(appState: state, injector: injector, captureWorker: worker)
        controller.frontmostBundleID = { "com.apple.notes" }
        controller.startTap = { _ in }
        controller.sttEngine = OLIVAPIClient.engineID
        controller.olivAPIConfiguration = try OLIVAPIConfiguration(url: url, apiKey: "synthetic-key")
        controller.server = ServerLink(defaults: UserDefaults(suiteName: suite)!)
        controller.kept = KeptRecordings()
        controller.kept.onRetry = { [weak controller] in controller?.retryKept() }
        controller.cleanupModelReady = { sidecar }
        controller.thisMacReady = { sidecar }
        controller.noticeObserver = { [weak self] in self?.said.append($0) }
        if sidecar {
            client?.close()
            client = SidecarClient(command: [try NativeTestSupport.executable(), "sidecar"])
            controller.sidecar = client
        }
        return controller
    }

    private func untilIdle() async throws {
        for _ in 0..<1000 where state.status != .idle { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(state.status, .idle)
    }

    private func dictate(_ controller: DictationController, _ shortcut: HoldShortcut = .pushToTalk) async throws {
        controller.handlePress(shortcut)
        try await Task.sleep(nanoseconds: 200_000_000)
        controller.handleRelease(shortcut)
        try await untilIdle()
    }

    // MARK: What becomes of the words

    func testATextIsPastedAndNothingIsKept() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today(final: "ส่งเมลให้ลูกค้า"))
        let controller = try controller(server.url)
        try await dictate(controller)
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["ส่งเมลให้ลูกค้า"])
        XCTAssertEqual(state.transcripts.entries.first?.details?.engineID, OLIVAPIClient.engineID)
        XCTAssertTrue(controller.kept.items.isEmpty)
        XCTAssertEqual(said, [])
    }

    /// The server is away, then back: every word said meanwhile becomes text.
    func testNothingSaidIsLostWhileTheServerIsAway() async throws {
        let away = try MockOLIVServer(MockOLIVServer.today())
        away.close()
        let controller = try controller(away.url)
        try await dictate(controller)
        try await dictate(controller)
        XCTAssertEqual(controller.kept.items.count, 2)
        XCTAssertEqual(controller.kept.items.map(\.samples), [samples, samples], "the whole recording")
        XCTAssertEqual(said, Array(repeating: "Can’t reach the server. Kept: OLIV menu › Try Again", count: 2))
        XCTAssertEqual(pasteboard.string(forType: .string), "the user's clipboard")

        controller.kept.retry()   // still away
        try await untilIdle()
        XCTAssertEqual(controller.kept.items.count, 2)
        XCTAssertEqual(said.count, 3)

        var number = 0
        let back = try MockOLIVServer { request in
            number += 1
            return MockOLIVServer.today(final: "ข้อความที่ \(number)")(request)
        }
        controller.olivAPIConfiguration = try OLIVAPIConfiguration(url: back.url, apiKey: "synthetic-key")
        controller.kept.retry()
        try await untilIdle()
        XCTAssertTrue(controller.kept.items.isEmpty)
        XCTAssertEqual(pasteboard.string(forType: .string), "ข้อความที่ 1\nข้อความที่ 2", "in the order they were said")
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["ข้อความที่ 2", "ข้อความที่ 1"])
        XCTAssertEqual(said.last, "It’s copied. Press ⌘V")
        XCTAssertEqual(pasted.count, 0, "never into whatever window is in front by then")
    }

    /// Every way a server can fail keeps the words, and says so.
    func testEveryFailureKeepsTheRecording() async throws {
        for (answer, brief) in [
            (MockOLIVServer.error(401, "x", "unauthorized"), "The server refused the key."),
            (MockOLIVServer.error(403, "x", "forbidden"), "The server refused the key."),
            (MockOLIVServer.error(413, "x", "payload_too_large"), "The server couldn’t finish."),
            (MockOLIVServer.error(429, "x", "rate_limited", headers: ["Retry-After": "60"]), "The server needs a pause."),
            (MockOLIVServer.error(502, "x", "inference_failed"), "The server couldn’t finish."),
            (.page(502, "<html>"), "Can’t reach the server."),
            (MockOLIVServer.error(503, "x", "unavailable"), "The server isn’t ready right now."),
            (MockOLIVServer.error(504, "x", "processing_timeout"), "The server took too long."),
            (.page(200, "<html>"), "The server couldn’t finish."),
            (.cut, "Can’t reach the server."),
        ] as [(MockOLIVServer.Answer, String)] {
            let server = try MockOLIVServer { _ in answer }
            let controller = try controller(server.url)
            try await dictate(controller)
            XCTAssertEqual(controller.kept.items.count, 1, brief)
            XCTAssertEqual(said, [brief + " Kept: OLIV menu › Try Again"])
        }
    }

    /// The pause a server asked for: the next recording is kept too, and the
    /// server is left alone.
    func testARecordingMadeDuringAPauseIsKept() async throws {
        let server = try MockOLIVServer { _ in MockOLIVServer.error(429, "x", "rate_limited", headers: ["Retry-After": "60"]) }
        let controller = try controller(server.url)
        try await dictate(controller)
        try await dictate(controller)
        XCTAssertEqual(controller.kept.items.count, 2)
        XCTAssertEqual(server.requests.count, 1)
    }

    func testAKeyClearedWhileSpeakingSendsNothingAndKeepsTheRecording() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        let controller = try controller(server.url)
        controller.handlePress()
        try await Task.sleep(nanoseconds: 200_000_000)
        controller.olivAPIConfiguration = nil
        controller.handleRelease()
        try await untilIdle()
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(controller.kept.items.count, 1)
        XCTAssertEqual(said, ["The server isn’t set up yet. Kept: OLIV menu › Try Again"])
    }

    // MARK: Where sound may go

    /// This Mac is chosen while the key is still held: the sound stays here.
    func testChoosingThisMacWhileSpeakingSendsNothing() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        let controller = try controller(server.url, sidecar: true)
        controller.handlePress()
        try await Task.sleep(nanoseconds: 200_000_000)
        controller.sttEngine = X1Profile.turboID
        controller.handleRelease()
        try await untilIdle()
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["Hello world."])
    }

    /// The model being here is not enough: the user has to have allowed it.
    func testThisMacHelpsOnlyIfAllowedAndReady() async throws {
        let away = try MockOLIVServer(MockOLIVServer.today())
        away.close()
        for (allowed, ready) in [(false, true), (true, false)] {
            let controller = try controller(away.url, sidecar: true)
            controller.server.thisMacHelps = allowed
            controller.thisMacReady = { ready }
            try await dictate(controller)
            XCTAssertEqual(controller.kept.items.count, 1)
            XCTAssertEqual(state.transcripts.entries.count, 0)
        }
        let controller = try controller(away.url, sidecar: true)
        controller.server.thisMacHelps = true
        controller.thisMacReady = { true }
        try await dictate(controller)
        XCTAssertTrue(controller.kept.items.isEmpty)
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["Hello world."])
        XCTAssertEqual(state.transcripts.entries.first?.details?.engineID, X1Profile.turboID)
        XCTAssertEqual(said, ["Can’t reach the server. This Mac did it instead."])
    }

    /// Something said with This Mac chosen, tried again after a server was
    /// chosen: it still never goes there.
    func testARecordingMadeForThisMacNeverGoesToAServer() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        let controller = try controller(server.url)
        controller.sidecar = SidecarClient(command: ["/no/such/worker"])
        controller.sttEngine = X1Profile.turboID
        try await dictate(controller)
        XCTAssertEqual(controller.kept.items.map(\.staysOnThisMac), [true])
        XCTAssertEqual(said, ["Couldn’t write it down. Kept: OLIV menu › Try Again"])

        controller.sttEngine = OLIVAPIClient.engineID
        controller.retryKept()
        try await untilIdle()
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(controller.kept.items.count, 1)

        let worker = SidecarClient(command: [try NativeTestSupport.executable(), "sidecar"])
        defer { worker.close() }
        controller.sidecar = worker
        controller.retryKept()
        try await untilIdle()
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello world.")
    }

    // MARK: Voice commands and translation with a server of today

    private func reader(selecting text: String?) -> SelectionReader {
        let accessibility = FakeAccessibility()
        accessibility.selected = text
        let reader = SelectionReader(pasteboard: pasteboard, accessibility: accessibility)
        reader.copyPoster = { true }
        reader.modifiersHeld = { false }
        reader.secureInputCheck = { false }
        reader.copyTimeout = 0.05
        return reader
    }

    /// The server hears the instruction; the edit is made here, and the
    /// selected text never leaves the Mac.
    func testAVoiceCommandUsesTheModelOnThisMac() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today(final: "ทำให้สุภาพขึ้น"))
        let controller = try controller(server.url, sidecar: true)
        controller.selectionReader = reader(selecting: "ส่งไฟล์มาด่วน")
        try await dictate(controller, .command)
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["[command|ทำให้สุภาพขึ้น] ส่งไฟล์มาด่วน"])
        XCTAssertEqual(server.requests.map(\.path), ["/v1/dictate"])
        XCTAssertFalse(String(decoding: server.requests[0].body, as: UTF8.self).contains("ส่งไฟล์มาด่วน"))
    }

    func testAVoiceCommandWithoutTheModelSaysSoBeforeAnyoneSpeaks() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        let controller = try controller(server.url)
        controller.selectionReader = reader(selecting: "ส่งไฟล์มาด่วน")
        controller.handlePress(.command)
        XCTAssertEqual(state.status, .idle, "nothing is recorded")
        XCTAssertEqual(said, ["Voice commands need OLIV X1 on this Mac. Get it in OLIV."])
        controller.handleRelease(.command)
        XCTAssertEqual(state.status, .idle)
        XCTAssertEqual(server.requests.count, 0)
        try await dictate(controller)
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["สวัสดี from the server"], "dictation goes on as before")
    }

    func testAVoiceCommandWhenTheServerIsAwayLeavesTheTextAlone() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        server.close()
        let controller = try controller(server.url, sidecar: true)
        controller.selectionReader = reader(selecting: "ส่งไฟล์มาด่วน")
        try await dictate(controller, .command)
        XCTAssertEqual(said, ["Can’t reach the server. Your text is unchanged."])
        XCTAssertTrue(controller.kept.items.isEmpty, "an instruction without its text is of no use later")
        XCTAssertEqual(state.transcripts.entries.count, 0)
    }

    func testTranslationWithAServer() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today(final: "พรุ่งนี้เจอกัน"))
        var controller = try controller(server.url, sidecar: true)
        try await dictate(controller, .translation)
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["[translate|] พรุ่งนี้เจอกัน"])

        controller = try self.controller(server.url)
        try await dictate(controller, .translation)
        XCTAssertEqual(state.transcripts.entries.map(\.text), ["พรุ่งนี้เจอกัน"])
        XCTAssertEqual(said, ["Typing English needs OLIV X1 on this Mac. Typed what you said."])
    }

    /// Something said to be translated is translated when it is tried again.
    func testATranslationTriedAgain() async throws {
        let away = try MockOLIVServer(MockOLIVServer.today())
        away.close()
        let controller = try controller(away.url, sidecar: true)
        try await dictate(controller, .translation)
        XCTAssertEqual(controller.kept.items.map(\.mode), [.translate])
        let back = try MockOLIVServer(MockOLIVServer.today(final: "พรุ่งนี้เจอกัน"))
        controller.olivAPIConfiguration = try OLIVAPIConfiguration(url: back.url, apiKey: "synthetic-key")
        controller.retryKept()
        try await untilIdle()
        XCTAssertEqual(pasteboard.string(forType: .string), "[translate|] พรุ่งนี้เจอกัน")
    }

    // MARK: Bookkeeping

    func testKeptRecordingsAreBounded() {
        let kept = KeptRecordings()
        let minutes9 = [Float](repeating: 0, count: 9 * 60 * 16_000)
        for _ in 0..<3 { kept.keep(KeptRecording(samples: minutes9, mode: .dictate, cleanup: true, staysOnThisMac: false)) }
        XCTAssertEqual(kept.items.count, 2, "18 minutes; the oldest went")
        kept.remove([kept.items[0].id])
        XCTAssertEqual(kept.items.count, 1)
        kept.removeAll()
        XCTAssertTrue(kept.items.isEmpty)
    }

    func testTheHelpOfThisMacIsOffUntilTurnedOnAndRemembered() {
        let suite = "oliv.server.link.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(ServerLink(defaults: defaults).thisMacHelps)
        ServerLink(defaults: defaults).thisMacHelps = true
        XCTAssertTrue(ServerLink(defaults: defaults).thisMacHelps)
    }
}
