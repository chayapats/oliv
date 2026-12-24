import XCTest
@testable import OLIV

/// "This Mac" or "A server": what is remembered, and what leaves the Mac.
@MainActor
final class ServerPlaceTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var keychain: InMemoryKeychain!

    override func setUp() async throws {
        suite = "oliv.server.place.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        keychain = InMemoryKeychain()
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func settings() -> OLIVSettings { OLIVSettings(defaults: defaults, keychain: keychain) }

    /// What 0.2.2 leaves behind when an OLIV API server is in use.
    private func saveAsVersion022(url: String, engine: String = "oliv-api") {
        defaults.set(engine, forKey: "oliv.engine")
        defaults.set(true, forKey: "oliv.api.enabled")
        defaults.set(url, forKey: "oliv.api.url")
        defaults.set(120, forKey: "oliv.api.timeout")
        keychain.set("synthetic-key", forAccount: "oliv-api-key")
    }

    private func settle(_ seconds: TimeInterval = 0.4) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: Words

    /// With This Mac, neither sound nor words go anywhere, also when a server
    /// is still saved.
    func testWithThisMacNoWordGoesToTheSavedServer() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        saveAsVersion022(url: server.url, engine: X1Profile.turboID)
        let settings = settings()
        XCTAssertEqual(settings.place, .thisMac)
        let sync = DictionarySync(defaults: defaults)
        sync.attach(to: settings)
        try await settle()
        settings.addDictionaryEntry(word: "ปัณณวิชญ์", correction: nil)
        try await settle(DictionarySync.editDelay + 0.4)
        sync.refresh()
        try await settle()
        XCTAssertEqual(server.requests.map { "\($0.method) \($0.path)" }, [])
        XCTAssertEqual(sync.status, .localOnly)
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["ปัณณวิชญ์"])
    }

    func testGoingBackToThisMacKeepsTheWordsAndSendsNothingMore() async throws {
        let entry: [String: Any] = ["id": "a", "word": "Grafana", "correction": NSNull(), "enabled": true,
                                    "starred": false, "source": "manual"]
        let server = try MockOLIVServer { _ in
            .json(200, ["ok": true, "revision": 3, "max_entries": 1000, "entries": [entry], "rejected": []])
        }
        saveAsVersion022(url: server.url)
        let settings = settings()
        let sync = DictionarySync(defaults: defaults)
        sync.attach(to: settings)
        try await settle()
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["Grafana"], "a server in use shares its words")
        let sent = server.requests.count
        XCTAssertEqual(sent, 1)

        settings.place = .thisMac
        sync.configurationChanged()
        settings.addDictionaryEntry(word: "Prometheus", correction: nil)
        settings.removeDictionaryEntry("a")
        try await settle(DictionarySync.editDelay + 0.4)
        XCTAssertEqual(server.requests.count, sent)
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["Prometheus"])
        XCTAssertEqual(sync.status, .localOnly)
        XCTAssertFalse(sync.serverAppliesDictionary)

        // Chosen again: what changed meanwhile is caught up.
        settings.place = .server
        sync.configurationChanged()
        try await settle()
        let ops = server.requests.last?.json["ops"] as? [[String: Any]] ?? []
        XCTAssertEqual(Set(ops.compactMap { $0["op"] as? String }), ["upsert", "delete"])
    }

    /// The place changes while an exchange is out: its answer changes nothing
    /// here, and nothing follows it.
    func testLeavingTheServerWhileWordsAreOnTheirWay() async throws {
        let server = try MockOLIVServer { .after(0.5, MockOLIVServer.today()($0)) }
        saveAsVersion022(url: server.url)
        let settings = settings()
        settings.addDictionaryEntry(word: "Prometheus", correction: nil)
        let sync = DictionarySync(defaults: defaults)
        sync.attach(to: settings)
        try await settle(0.2)
        XCTAssertEqual(server.requests.count, 1)
        settings.place = .thisMac
        sync.configurationChanged()
        try await settle(1)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["Prometheus"])
        XCTAssertEqual(sync.status, .localOnly)
    }

    // MARK: The choice

    /// Someone on 0.2.2 who dictates through a server goes on as before.
    func testAServerInUseIn022StaysInUse() throws {
        saveAsVersion022(url: "https://oliv.example.com")
        let settings = settings()
        XCTAssertEqual(settings.place, .server)
        XCTAssertEqual(settings.serverInUse, try OLIVAPIConfiguration(url: "https://oliv.example.com", apiKey: "synthetic-key"))
        XCTAssertTrue(DictationController.provider(engine: settings.engineID, sidecar: nil,
                                                   apiConfiguration: settings.olivAPIConfiguration) is OLIVAPIClient)
        XCTAssertEqual(self.settings().place, .server, "and after the next start")
    }

    func testOtherEnginesOf022AreThisMac() {
        for engine in ["typhoon-turbo-mlx", "openspeech-int8", "pathumma-mlx", "mlx-large-v3", "groq-large-v3", "unheard-of"] {
            saveAsVersion022(url: "https://oliv.example.com", engine: engine)
            let settings = settings()
            XCTAssertEqual(settings.place, .thisMac, engine)
            XCTAssertNil(settings.serverInUse, engine)
            XCTAssertNotNil(settings.olivAPIConfiguration, "\(engine): the saved server is still there to choose")
        }
    }

    func testTheChoiceIsRememberedBothWays() {
        let settings = settings()
        XCTAssertEqual(settings.place, .thisMac)
        settings.useServer(url: "https://oliv.example.com", key: "synthetic-key")
        XCTAssertEqual(self.settings().place, .server)
        settings.place = .thisMac
        XCTAssertEqual(self.settings().place, .thisMac)
        XCTAssertNotNil(self.settings().olivAPIConfiguration)
    }

    /// The Keychain may not give the key at one start (locked, a refused
    /// question): that is not the user choosing this Mac.
    func testAKeyThatCannotBeReadDoesNotUndoTheChoice() {
        saveAsVersion022(url: "https://oliv.example.com")
        keychain.set(nil, forAccount: KeychainStore.olivAPIAccount)
        XCTAssertEqual(settings().place, .server)
        XCTAssertNil(settings().serverInUse)
        keychain.set("synthetic-key", forAccount: KeychainStore.olivAPIAccount)
        XCTAssertNotNil(settings().serverInUse)
    }

    func testForgettingTheServerLeavesNothingBehind() {
        let settings = settings()
        settings.useServer(url: "https://oliv.example.com", key: "synthetic-key")
        settings.forgetServer()
        XCTAssertEqual(settings.place, .thisMac)
        XCTAssertNil(settings.olivAPIConfiguration)
        XCTAssertNil(keychain.string(forAccount: KeychainStore.olivAPIAccount))
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { "\($0)".contains("oliv.example.com") })
    }

    /// Another server is set up while one is in use: at no moment does the app
    /// hold the old key with the new address, or the new key with the old one.
    func testChangingServersNeverMixesKeyAndAddress() {
        let settings = settings()
        settings.useServer(url: "https://one.example.com", key: "key-one")
        var seen: Set<String> = []
        settings.onChange = { [weak settings] in
            if let c = settings?.olivAPIConfiguration { seen.insert(c.host + " " + c.apiKey) }
        }
        settings.useServer(url: "https://two.example.com", key: "key-two")
        XCTAssertEqual(seen, ["two.example.com key-two"])
        XCTAssertEqual(settings.place, .server)

        // Testing the server in use again does not leave it, not even briefly:
        // a recording that is going on would move to this Mac.
        var changes = 0
        settings.onChange = { changes += 1 }
        settings.useServer(url: "https://two.example.com", key: "key-two")
        XCTAssertEqual(changes, 0)
    }
}
