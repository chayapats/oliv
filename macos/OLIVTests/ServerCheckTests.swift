import XCTest
@testable import OLIV

/// The one button that tests a server: what it sends, what it says, and when
/// the server becomes the place.
@MainActor
final class ServerCheckTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "oliv.server.check.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func settings() -> OLIVSettings { OLIVSettings(defaults: defaults, keychain: InMemoryKeychain()) }

    private func check(_ server: MockOLIVServer, key: String = "synthetic-key") async -> Result<ServerReport, ServerProblem> {
        await ServerCheck(timeout: 10).run(address: server.url, key: key)
    }

    func testAnAddressAsPeoplePasteIt() {
        for (typed, clean) in [
            ("  https://oliv.example.com/ \n", "https://oliv.example.com"),
            ("oliv.example.com", "https://oliv.example.com"),
            ("https://oliv.example.com/v1/dictate", "https://oliv.example.com"),
            ("https://oliv.example.com/v1", "https://oliv.example.com"),
            ("https://oliv.example.com/v1/", "https://oliv.example.com"),
            ("https://oliv.example.com/health", "https://oliv.example.com"),
            ("https://example.com/speech/v1/dictionary", "https://example.com/speech"),
            ("https://example.com/v12", "https://example.com/v12"),
            ("192.168.1.20:8083", "http://192.168.1.20:8083"),
            ("100.64.3.4:8083", "http://100.64.3.4:8083"),
            ("localhost:8083", "http://localhost:8083"),
            ("8.8.8.8:8083", "https://8.8.8.8:8083"),
            ("http://oliv.example.com", "http://oliv.example.com"),
            ("", ""), ("https://", "https://"),
        ] {
            XCTAssertEqual(ServerAddress.clean(typed), clean, typed)
        }
    }

    func testTodaysServerPassesAndGetsNoSoundOrWords() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        let result = await check(server)
        XCTAssertEqual(result, .success(ServerReport(host: "127.0.0.1", keyChecked: true, maxSeconds: 120)))
        XCTAssertEqual(server.requests.map { "\($0.method) \($0.path)" }, ["GET /health", "GET /v1/dictionary"])
        XCTAssertNil(server.requests[0].key, "the address answers first, then it gets the key")
        XCTAssertEqual(server.requests[1].key, "Bearer synthetic-key")
        XCTAssertTrue(server.requests.allSatisfy { $0.body.isEmpty })
    }

    /// A wrong address is somebody else's server: it must never see the key.
    func testAnotherWebsiteNeverSeesTheKey() async throws {
        let site = try MockOLIVServer { _ in .page(200, "<html>Welcome</html>") }
        guard case .failure(let problem) = await check(site) else { return XCTFail() }
        XCTAssertEqual(problem, ServerProblem(OLIVAPIError.invalidReply))
        XCTAssertNotNil(problem.next)
        XCTAssertEqual(site.requests.count, 1)
        XCTAssertNil(site.requests[0].key)
    }

    func testAServerFromBeforeTheWordListPassesWithTheKeyUntried() async throws {
        let server = try MockOLIVServer { request in
            request.path == "/health" ? .json(200, ["ok": true]) : MockOLIVServer.error(404, "not found", "not_found")
        }
        let result = await check(server)
        XCTAssertEqual(result, .success(ServerReport(host: "127.0.0.1", keyChecked: false)))
    }

    func testEveryProblemSaysWhatToDoNext() async throws {
        for (status, what) in [(401, "The server doesn’t accept this key."), (403, "This key isn’t allowed to dictate."),
                               (429, "The key has reached its limit, or is in use somewhere else."),
                               (503, "The server isn’t ready right now."), (500, "The server couldn’t finish.")] {
            let server = try MockOLIVServer { request in
                request.path == "/health" ? .json(200, ["ok": true]) : MockOLIVServer.error(status, "private detail", "code")
            }
            guard case .failure(let problem) = await check(server) else { XCTFail("\(status)"); continue }
            XCTAssertEqual(problem.what, what)
            XCTAssertNotNil(problem.next, "\(status)")
            XCTAssertFalse("\(problem)".contains("private detail"))
        }
        for error in [OLIVAPIError.offline, .localNetwork, .hostNotFound, .refused, .noAnswer, .timeout, .certificate, .network] {
            XCTAssertNotNil(ServerProblem(error).next, "\(error)")
        }
        let silent = try MockOLIVServer { _ in .never }
        let start = Date()
        guard case .failure(let problem) = await check(silent) else { return XCTFail() }
        XCTAssertEqual(problem, ServerProblem(OLIVAPIError.noAnswer))
        XCTAssertLessThan(Date().timeIntervalSince(start), 12)
    }

    // MARK: The form

    private func waitForResult(_ form: ServerForm) async throws {
        for _ in 0..<200 where form.state == .testing { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testPasteTestDone() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        let settings = settings()
        let form = ServerForm()
        form.load(settings)
        form.choose(.server, settings)
        XCTAssertEqual(settings.place, .thisMac, "opening the row changes nothing yet")
        form.address = "127.0.0.1:\(server.port)/v1/dictate"
        form.key = " synthetic-key\n"
        XCTAssertNil(settings.olivAPIConfiguration, "nor does typing")
        form.testAndUse(settings)
        XCTAssertEqual(form.state, .testing)
        XCTAssertEqual(settings.place, .thisMac)
        try await waitForResult(form)
        XCTAssertEqual(form.state, .passed(ServerReport(host: "127.0.0.1")))
        XCTAssertEqual(settings.place, .server)
        XCTAssertEqual(settings.serverInUse, try OLIVAPIConfiguration(url: server.url, apiKey: "synthetic-key"))
        XCTAssertTrue(form.isInUse(settings))
    }

    func testAFailedTestLeavesEverythingAsItWas() async throws {
        let settings = settings()
        settings.useServer(url: "https://oliv.example.com", key: "good-key")
        let form = ServerForm(check: { _, _ in .failure(ServerProblem(OLIVAPIError.http(401))) })
        form.load(settings)
        XCTAssertTrue(form.isInUse(settings))
        form.key = "other-key"
        XCTAssertFalse(form.isInUse(settings))
        form.testAndUse(settings)
        try await waitForResult(form)
        XCTAssertEqual(form.state, .failed(ServerProblem(OLIVAPIError.http(401))))
        XCTAssertEqual(settings.serverInUse?.apiKey, "good-key")
        form.address = "https://two.example.com"
        XCTAssertEqual(form.state, .idle, "an old result does not stay beside a new address")
    }

    /// Choosing This Mac while the test runs is the last word.
    func testThisMacWinsOverATestThatIsStillRunning() async throws {
        let settings = settings()
        let form = ServerForm(check: { _, _ in
            try? await Task.sleep(nanoseconds: 200_000_000)
            return .success(ServerReport(host: "oliv.example.com"))
        })
        form.load(settings)
        form.choose(.server, settings)
        form.address = "https://oliv.example.com"
        form.key = "synthetic-key"
        form.testAndUse(settings)
        form.choose(.thisMac, settings)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(settings.place, .thisMac)
        XCTAssertNil(settings.olivAPIConfiguration)
        XCTAssertEqual(form.state, .idle)
    }

    func testMissingFieldsAndRemoving() {
        let settings = settings()
        let form = ServerForm()
        form.load(settings)
        form.choose(.server, settings)
        form.testAndUse(settings)
        XCTAssertEqual(form.state, .failed(ServerProblem(what: "Type the server’s address first.")))
        form.address = "https://oliv.example.com"
        form.testAndUse(settings)
        XCTAssertEqual(form.state, .failed(ServerProblem(what: "Paste your key first.")))

        settings.useServer(url: "https://oliv.example.com", key: "synthetic-key")
        form.load(settings)
        form.remove(settings)
        XCTAssertEqual([form.address, form.key], ["", ""])
        XCTAssertEqual(form.choice, .thisMac)
        XCTAssertEqual(settings.place, .thisMac)
    }
}
