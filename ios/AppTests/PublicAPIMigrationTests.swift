import Foundation
import XCTest
import OlivCore
@testable import Oliv

final class PublicAPIMigrationTests: XCTestCase {
    func testDefaultURLComesOnlyFromTheBuildsInfoPlist() {
        XCTAssertEqual(AppSettings.defaultServerURL(from: nil), "")
        XCTAssertEqual(AppSettings.defaultServerURL(from: [:]), "")
        XCTAssertEqual(AppSettings.defaultServerURL(from: ["OLIVDefaultAPIURL": ""]), "")
        XCTAssertEqual(AppSettings.defaultServerURL(from: ["OLIVDefaultAPIURL": 42]), "")
        XCTAssertEqual(AppSettings.defaultServerURL(
            from: ["OLIVDefaultAPIURL": " https://oliv.example.com \n"]), "https://oliv.example.com")
        XCTAssertEqual(AppSettings().serverURL, AppSettings.defaultServerURL)
    }

    @MainActor
    func testAKeyWithNoKnownOriginMustBeEnteredAgain() async throws {
        for damaged in [false, true] {
            let directory = migrationTestDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            if damaged {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data("{".utf8).write(to: directory.appendingPathComponent("settings.json"))
            }
            let credentials = MemoryCredentialStore(token: "left-from-before")
            let service = PublicAPITestService()
            let model = AppModel(directory: directory, credentials: credentials,
                capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                clientFactory: { _ in service })
            model.settings.serverURL = "https://chosen.example.com"
            model.saveSettings()
            XCTAssertNotNil(model.message)
            XCTAssertNil(model.settings.credentialBinding)
            await model.cleanText("must stay here")
            let sent = await service.counts()
            XCTAssertEqual(sent.clean, 0)

            model.tokenInput = "entered-again"
            model.saveSettings()
            XCTAssertNil(model.message)
            XCTAssertTrue(model.isConfigured)
        }
    }

    @MainActor
    func testAnInstallThatMustReconnectDoesNotReenterSetup() throws {
        let directory = migrationTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var saved = AppSettings()
        saved.requiresNewAPIKey = true
        saved.finishedSetup = nil
        try writeSettings(saved, directory: directory)
        let model = AppModel(directory: directory, credentials: MemoryCredentialStore(),
                             capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                             clientFactory: { _ in PublicAPITestService() })
        XCTAssertFalse(model.isConfigured)
        XCTAssertFalse(model.isInSetup)
    }

    @MainActor
    func testVocabularyAndReplacementsMoveIntoTheDictionaryOnce() throws {
        let directory = migrationTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeSettings(AppSettings(), legacyVocabulary: "OLIV\nกราฟาน่า",
                          legacyReplacements: [ReplacementRule(spoken: "กราฟาน่า", written: "Grafana")],
                          directory: directory)
        let open = {
            AppModel(directory: directory, credentials: MemoryCredentialStore(),
                     capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                     clientFactory: { _ in PublicAPITestService() })
        }
        let model = open()
        XCTAssertEqual(model.dictionary.entries.map(\.word), ["OLIV", "กราฟาน่า", "Grafana"])
        XCTAssertEqual(model.currentOptions.replacements.map(\.written), ["Grafana"])
        XCTAssertEqual(open().dictionary.entries.count, 3, "migrated once, not again")
    }

    @MainActor
    func testCustomEndpointsAndTheirExistingPreferencesAreNotMigrated() throws {
        for endpoint in ["https://custom.example/oliv", "http://192.168.1.10:8083",
                         "http://100.64.0.10:8083/custom"] {
            let directory = migrationTestDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            var settings = AppSettings()
            settings.serverURL = endpoint
            settings.allowsInsecureHTTP = endpoint.hasPrefix("http:")
            settings.credentialBinding = "existing-custom-binding"
            settings.requiresNewAPIKey = nil
            try writeSettings(settings, legacyVocabulary: "Keep this custom setup", directory: directory)
            let settingsURL = directory.appendingPathComponent("settings.json")
            let originalData = try Data(contentsOf: settingsURL)
            let credentials = MemoryCredentialStore(token: "custom-server-key")
            let service = PublicAPITestService()
            let model = AppModel(directory: directory, credentials: credentials,
                capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                clientFactory: { _ in service })

            XCTAssertEqual(model.settings, settings)
            XCTAssertEqual(try Data(contentsOf: settingsURL), originalData)
            XCTAssertEqual(model.dictionary.entries.map(\.word), ["Keep this custom setup"])
            XCTAssertEqual(try credentials.read(), "custom-server-key")
        }
    }

    @MainActor
    func testPublicHealthWorksWithoutAStoredKeyAndNeverSubmitsInference() async throws {
        let directory = migrationTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = FixtureAudioCapture(directory: directory)
        let credentials = MemoryCredentialStore()
        let service = PublicAPITestService()
        var healthConfigurations: [OlivConfiguration] = []
        let model = AppModel(directory: directory, credentials: credentials, capture: capture,
            liveActivitiesEnabled: false, clientFactory: { configuration in
                healthConfigurations.append(configuration)
                return service
            })
        XCTAssertEqual(model.settings.serverURL, AppSettings.defaultServerURL)
        model.settings.serverURL = "https://oliv.example.com"
        model.tokenInput = "test-token"
        XCTAssertFalse(model.hasToken)
        XCTAssertFalse(model.isConfigured)
        await model.checkConnection()

        let counts = await service.counts()
        XCTAssertEqual(counts.health, 1)
        XCTAssertEqual(counts.clean, 0)
        XCTAssertEqual(counts.dictate, 0)
        XCTAssertEqual(healthConfigurations.count, 1)
        XCTAssertFalse(try XCTUnwrap(healthConfigurations.first).token.isEmpty,
                       "The unauthenticated GET may use a non-secret configuration placeholder")
        XCTAssertNil(try credentials.read())
        XCTAssertFalse(model.isCheckingConnection)
        XCTAssertEqual(model.connectionMessage, "Server found. Save your settings to check your API key.")
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(capture.startCount, 0)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertNil(model.latest)
    }

    @MainActor
    func testRateLimitPersistsCooldownAndKeepsNewRecordingsDurableWithoutAutomaticRetry() async throws {
        let deadline = Date().addingTimeInterval(600)
        let h = try PublicAPIHarness(mode: .dictationRateLimit(deadline))
        defer { h.removeDirectory() }
        h.model.saveDictionaryEntry(word: "Original options", correction: nil)
        await h.model.startInForeground()
        await h.model.stopFromIntent()
        XCTAssertEqual(h.model.phase, .failed)
        XCTAssertEqual(h.model.pending.count, 1)
        XCTAssertNil(h.capture.startedAt, "The microphone must be released even on a quota failure")
        let store = try RetryCooldownStore(directory: h.directory)
        let storedDeadline = try XCTUnwrap(store.until())
        XCTAssertEqual(storedDeadline.timeIntervalSince1970, deadline.timeIntervalSince1970, accuracy: 0.01)
        try await Task.sleep(for: .milliseconds(250))
        let afterFailure = await h.service.counts()
        XCTAssertEqual(afterFailure.dictate, 1, "A rate-limit response must not schedule automatic retries")

        // A user can still capture a new thought; cooldown applies to submission.
        await h.model.startInForeground()
        XCTAssertEqual(h.model.phase, .recording)
        await h.model.stopFromIntent()
        XCTAssertEqual(h.model.phase, .failed)
        XCTAssertEqual(h.model.pending.count, 2)
        let afterSecondRecording = await h.service.counts()
        XCTAssertEqual(afterSecondRecording.dictate, 1)
        let recordings = try PendingRecordingStore(directory: h.directory.appendingPathComponent("Pending"))
        for item in h.model.pending {
            XCTAssertGreaterThan(try recordings.audio(for: item.id).count, 44)
            XCTAssertEqual(item.options.vocabulary, ["Original options"])
        }
        XCTAssertTrue(h.model.history.isEmpty)
        XCTAssertNil(h.model.latest)
        XCTAssertNil(h.capture.startedAt)
    }

    @MainActor
    func testPersistedCooldownSurvivesRestartAndEndpointOrKeyChanges() async throws {
        let h = try PublicAPIHarness()
        defer { h.removeDirectory() }
        let deadline = Date().addingTimeInterval(600)
        try RetryCooldownStore(directory: h.directory).record(until: deadline)
        let recordings = try PendingRecordingStore(directory: h.directory.appendingPathComponent("Pending"))
        let item = try recordings.enqueue(wav: testWAV(), options: OlivOptions(vocabulary: ["saved retry"]))
        h.model.settings.serverURL = "https://different.example"
        h.model.tokenInput = "test-token"
        h.model.tokenInput = "different-api-key"
        h.model.saveSettings()
        XCTAssertNil(h.model.message)
        XCTAssertTrue(h.model.isConfigured)
        let reopened = AppModel(directory: h.directory, credentials: h.credentials,
            capture: FixtureAudioCapture(directory: h.directory), liveActivitiesEnabled: false,
            clientFactory: { _ in h.service })
        XCTAssertTrue(reopened.isConfigured)
        await reopened.retry(try XCTUnwrap(reopened.pending.first))
        XCTAssertEqual(reopened.phase, .failed)
        XCTAssertEqual(reopened.pending.map(\.id), [item.id])
        XCTAssertGreaterThan(try recordings.audio(for: item.id).count, 44)

        reopened.cleanupDraft = "Draft still belongs to the user"
        await reopened.cleanText(reopened.cleanupDraft)
        XCTAssertEqual(reopened.cleanupDraft, "Draft still belongs to the user")
        XCTAssertEqual(reopened.phase, .failed)
        let counts = await h.service.counts()
        XCTAssertEqual(counts.dictate, 0)
        XCTAssertEqual(counts.clean, 0)
        let storedDeadline = try XCTUnwrap(RetryCooldownStore(directory: h.directory).until())
        XCTAssertEqual(storedDeadline.timeIntervalSince1970, deadline.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertTrue(reopened.history.isEmpty)
        XCTAssertNil(reopened.latest)
    }

    @MainActor
    func testCleanupRateLimitPreservesDraftAndAlsoBlocksLaterDictationSubmission() async throws {
        let deadline = Date().addingTimeInterval(600)
        let h = try PublicAPIHarness(mode: .cleanupRateLimit(deadline))
        defer { h.removeDirectory() }
        let draft = "ยังต้องแก้ draft นี้\nKeep this exact text"
        h.model.cleanupDraft = draft
        await h.model.cleanText(draft)
        XCTAssertEqual(h.model.phase, .failed)
        XCTAssertEqual(h.model.cleanupDraft, draft)
        XCTAssertTrue(h.model.history.isEmpty)
        XCTAssertTrue(h.model.pending.isEmpty)
        let storedDeadline = try XCTUnwrap(RetryCooldownStore(directory: h.directory).until())
        XCTAssertEqual(storedDeadline.timeIntervalSince1970, deadline.timeIntervalSince1970, accuracy: 0.01)

        await h.model.cleanText(draft)
        await h.model.startInForeground()
        XCTAssertEqual(h.model.phase, .recording)
        await h.model.stopFromIntent()
        let counts = await h.service.counts()
        XCTAssertEqual(counts.clean, 1)
        XCTAssertEqual(counts.dictate, 0)
        XCTAssertEqual(h.model.cleanupDraft, draft)
        XCTAssertEqual(h.model.pending.count, 1)
        XCTAssertTrue(h.model.history.isEmpty)
        XCTAssertNil(h.model.latest)
        XCTAssertNil(h.capture.startedAt)
    }
}

@MainActor
private struct PublicAPIHarness {
    let directory: URL
    let capture: FixtureAudioCapture
    let credentials: MemoryCredentialStore
    let service: PublicAPITestService
    let model: AppModel

    init(mode: PublicAPITestService.Mode = .success) throws {
        directory = migrationTestDirectory()
        capture = FixtureAudioCapture(directory: directory)
        credentials = MemoryCredentialStore(token: "public-fixture-key")
        service = PublicAPITestService(mode: mode)
        let service = self.service
        model = AppModel(directory: directory, credentials: credentials, capture: capture,
            liveActivitiesEnabled: false, clientFactory: { _ in service })
        model.settings.serverURL = "https://oliv.example.com"
        model.tokenInput = "test-token"
        model.settings.autoCopy = false
        model.saveSettings()
        XCTAssertNil(model.message)
        XCTAssertTrue(model.isConfigured)
    }

    func removeDirectory() { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
final class FirstRunSetupTests: XCTestCase {
    private func makeModel(credentials: MemoryCredentialStore = MemoryCredentialStore()) -> (AppModel, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(directory: directory, credentials: credentials,
                             capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                             clientFactory: { _ in PublicAPITestService() })
        return (model, directory)
    }

    /// First-run setup leaves for Settings; saving a connection the server
    /// accepts brings it back for its remaining steps.
    private func connectFromSetup(_ model: AppModel) async {
        model.connectFromSetup()
        model.settings.serverURL = "https://own.example.com"
        model.tokenInput = "my-own-key"
        model.saveSettings()
        await settle { model.isInSetup }
    }

    /// The server check after a save runs on its own task.
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testReopeningContinuesSetupAfterConnecting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let credentials = MemoryCredentialStore(token: nil)
        func open() -> AppModel {
            AppModel(directory: directory, credentials: credentials,
                     capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                     clientFactory: { _ in PublicAPITestService() })
        }
        let first = open()
        await connectFromSetup(first)
        XCTAssertTrue(first.isConfigured)
        XCTAssertTrue(first.isInSetup)
        let reopened = open()
        XCTAssertTrue(reopened.isConfigured)
        XCTAssertTrue(reopened.isInSetup)
        reopened.finishSetup()
        XCTAssertFalse(open().isInSetup)
    }

    /// A mistyped address or key passes the local checks. Setup must not cover
    /// Settings then: the first recording would fail with no way back.
    func testAConnectionTheServerRefusesStaysInSettings() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = TestServerAnswer()
        let model = AppModel(directory: directory, credentials: MemoryCredentialStore(token: nil),
                             capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                             clientFactory: { _ in PublicAPITestService(mode: server.acceptsKey ? .success : .wrongKey) })
        model.connectFromSetup()
        model.settings.serverURL = "https://own.example.com"
        model.tokenInput = "mistyped-key"
        model.saveSettings()
        await settle { model.connectionMessage != "Settings saved." && !model.isCheckingConnection }
        XCTAssertFalse(model.isInSetup, "Settings must stay open to correct the key")
        XCTAssertNotEqual(model.connectionMessage, "Connected. Your API key works.")
        XCTAssertEqual(model.settings.finishedSetup, false)

        server.acceptsKey = true
        model.tokenInput = "my-own-key"
        model.saveSettings()
        await settle { model.isInSetup }
        XCTAssertTrue(model.isInSetup)
    }

    func testLeavingSetupToConnectKeepsItUnfinished() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let credentials = MemoryCredentialStore(token: nil)
        func open() -> AppModel {
            AppModel(directory: directory, credentials: credentials,
                     capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                     clientFactory: { _ in PublicAPITestService() })
        }
        let first = open()
        first.connectFromSetup()
        XCTAssertFalse(first.isInSetup, "Settings must be reachable")
        XCTAssertEqual(first.selectedTab, 2)
        // Quit before connecting: the next launch starts setup again.
        XCTAssertTrue(open().isInSetup)
        XCTAssertFalse(open().isConfigured)
    }

    func testDeniedMicrophoneIsVisibleWithoutAnotherSignal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let capture = FixtureAudioCapture(directory: directory)
        capture.hasPermission = false
        capture.permissionDenied = true
        let model = AppModel(directory: directory, credentials: MemoryCredentialStore(token: nil), capture: capture,
                             liveActivitiesEnabled: false, clientFactory: { _ in PublicAPITestService() })
        XCTAssertFalse(model.microphoneDenied)
        let granted = await model.requestMicrophone()
        XCTAssertFalse(granted)
        XCTAssertTrue(model.microphoneDenied)
    }

    func testEngineRetryLeavesTheMainActorFree() async throws {
        var attempts = 0
        var otherWorkRan = false
        Task { @MainActor in otherWorkRan = true }
        try await AudioCaptureService.startWithRetry(delay: .milliseconds(10), isCurrent: { true }) {
            attempts += 1
            if attempts == 2 { XCTAssertTrue(otherWorkRan) }
            if attempts < 3 { throw URLError(.unknown) }
        }
        XCTAssertEqual(attempts, 3)
    }

    func testEngineRetryStopsWhenItsStartWasDiscarded() async throws {
        var attempts = 0
        do {
            try await AudioCaptureService.startWithRetry(delay: .milliseconds(1), isCurrent: { false }) {
                attempts += 1
                throw URLError(.unknown)
            }
            XCTFail("Expected the discarded start to stop")
        } catch { XCTAssertTrue(error is AudioStartSuperseded) }
        XCTAssertEqual(attempts, 1)
    }

    func testEngineRetryReportsTheLastFailure() async throws {
        do {
            try await AudioCaptureService.startWithRetry(delay: .milliseconds(1), isCurrent: { true }) {
                throw URLError(.unknown)
            }
            XCTFail("Expected the last failure")
        } catch { XCTAssertEqual((error as? URLError)?.code, .unknown) }
    }

    func testEditingTheAddressNeverReopensSetupForAConnectedUser() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let credentials = MemoryCredentialStore(token: "existing-key")
        let first = AppModel(directory: directory, credentials: credentials,
                             capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                             clientFactory: { _ in PublicAPITestService() })
        first.settings.serverURL = "https://own.example.com"
        first.tokenInput = "test-token"
        first.saveSettings()
        // An install from before setup existed has no finishedSetup value.
        first.settings.finishedSetup = nil
        first.saveSettings()
        let upgraded = AppModel(directory: directory, credentials: credentials,
                                capture: FixtureAudioCapture(directory: directory), liveActivitiesEnabled: false,
                                clientFactory: { _ in PublicAPITestService() })
        XCTAssertFalse(upgraded.isInSetup)
        upgraded.settings.serverURL = "https://own.example.com/edited"
        upgraded.tokenInput = "test-token"
        XCTAssertFalse(upgraded.isInSetup)
    }

    func testSetupStaysOpenAfterConnectingUntilFinished() async throws {
        let (model, directory) = makeModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(model.isInSetup)
        await connectFromSetup(model)
        XCTAssertTrue(model.isConfigured)
        XCTAssertTrue(model.isInSetup)
        model.finishSetup()
        XCTAssertFalse(model.isInSetup)
        // A later save is an ordinary save: setup stays finished.
        model.tokenInput = "another-key"
        model.saveSettings()
        XCTAssertFalse(model.isInSetup)
    }
}

/// What the test server says to a key, changed between saves.
private final class TestServerAnswer: @unchecked Sendable {
    var acceptsKey = false
}

private actor PublicAPITestService: OlivServing {
    enum Mode: Sendable { case success, wrongKey, dictationRateLimit(Date), cleanupRateLimit(Date) }
    struct Counts: Sendable { let health: Int; let dictate: Int; let clean: Int }
    let mode: Mode
    private var healthCalls = 0
    private var dictateCalls = 0
    private var cleanCalls = 0

    init(mode: Mode = .success) { self.mode = mode }
    func counts() -> Counts { Counts(health: healthCalls, dictate: dictateCalls, clean: cleanCalls) }
    func verifyKey() async throws {
        if case .wrongKey = mode { throw OlivError.unauthorized }
    }
    func health() async throws -> ServerHealth {
        healthCalls += 1
        return try JSONDecoder().decode(ServerHealth.self, from: Data(#"{"ok":true}"#.utf8))
    }
    func dictate(wav: Data, options: OlivOptions) async throws -> DictationReply {
        dictateCalls += 1
        _ = try WAVMetadata(data: wav)
        if case .dictationRateLimit(let deadline) = mode { throw OlivError.rateLimited(retryAfter: deadline) }
        return DictationReply(raw: "Synthetic result", finalText: "Synthetic result")
    }
    func clean(text: String, options: OlivOptions) async throws -> DictationReply {
        cleanCalls += 1
        if case .cleanupRateLimit(let deadline) = mode { throw OlivError.rateLimited(retryAfter: deadline) }
        return DictationReply(raw: text, finalText: text)
    }
}

private func migrationTestDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("OlivPublicAPITests-\(UUID())", isDirectory: true)
}

/// settings.json as an older build wrote it, optionally with the
/// pre-Dictionary vocabulary/replacement fields.
private func writeSettings(_ settings: AppSettings, legacyVocabulary: String? = nil,
                           legacyReplacements: [ReplacementRule]? = nil, directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
    if let legacyVocabulary { object["vocabularyText"] = legacyVocabulary }
    if let legacyReplacements {
        object["replacements"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyReplacements))
    }
    try JSONSerialization.data(withJSONObject: object).write(to: directory.appendingPathComponent("settings.json"))
}

private func testWAV() throws -> Data {
    try WAVEncoder.encode(samples: .init(repeating: 100, count: 16_000))
}
