import XCTest
@testable import OLIV

@MainActor
final class OLIVAPISettingsTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    override func setUpWithError() throws {
        suite = "oliv.api.settings.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDownWithError() throws { defaults.removePersistentDomain(forName: suite) }

    func testAPIIsOffByDefaultAndRequiresOptInAndValidConfiguration() {
        let settings = OLIVSettings(defaults: defaults, keychain: InMemoryKeychain())
        XCTAssertFalse(settings.olivAPIEnabled)
        XCTAssertEqual(settings.olivAPIURL, "")
        XCTAssertEqual(settings.olivAPITimeout, 120)
        settings.olivAPIKey = "dummy-key"
        XCTAssertNil(settings.olivAPIConfiguration)
        settings.olivAPIEnabled = true
        // No built-in server: enabling with a key but no URL stays unavailable.
        XCTAssertNil(settings.olivAPIConfiguration)
        XCTAssertNotNil(settings.olivAPIConfigurationError)
        settings.olivAPIURL = "https://oliv.example.com"
        XCTAssertNotNil(settings.olivAPIConfiguration)
        settings.olivAPIURL = "http://public.example.test"
        XCTAssertNil(settings.olivAPIConfiguration)
        XCTAssertNotNil(settings.olivAPIConfigurationError)
    }

    func testDefaultURLComesOnlyFromTheBuildsInfoPlist() {
        XCTAssertEqual(OLIVAPIConfiguration.defaultURL(from: nil), "")
        XCTAssertEqual(OLIVAPIConfiguration.defaultURL(from: [:]), "")
        XCTAssertEqual(OLIVAPIConfiguration.defaultURL(from: ["OLIVDefaultAPIURL": ""]), "")
        XCTAssertEqual(OLIVAPIConfiguration.defaultURL(from: ["OLIVDefaultAPIURL": 42]), "")
        XCTAssertEqual(
            OLIVAPIConfiguration.defaultURL(from: ["OLIVDefaultAPIURL": " https://oliv.example.com \n"]),
            "https://oliv.example.com")
    }

    func testAPIKeyUsesSeparateKeychainAccount() {
        let keychain = InMemoryKeychain()
        let settings = OLIVSettings(defaults: defaults, keychain: keychain)
        keychain.set("groq-dummy", forAccount: "groq-api-key")   // left by OLIV 0.2
        settings.olivAPIURL = "https://oliv.example.com"
        settings.olivAPIKey = "oliv-dummy"
        settings.olivAPIEnabled = true
        XCTAssertEqual(keychain.string(forAccount: KeychainStore.olivAPIAccount), "oliv-dummy")
        XCTAssertEqual(keychain.string(forAccount: "groq-api-key"), "groq-dummy")
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { ($0 as? String) == "oliv-dummy" })
        let reloaded = OLIVSettings(defaults: defaults, keychain: keychain)
        XCTAssertNotNil(reloaded.olivAPIConfiguration)
        reloaded.olivAPIEnabled = false
        XCTAssertNil(reloaded.olivAPIConfiguration)
        XCTAssertEqual(keychain.string(forAccount: "groq-api-key"), "groq-dummy")
    }

    func testRoutingAndRecordingLimitsDoNotLaunchSidecarForAPI() throws {
        let sidecar = SidecarClient(command: ["/no/such/sidecar"])
        let config = try OLIVAPIConfiguration(url: "https://example.test", apiKey: "dummy")
        XCTAssertTrue(DictationController.provider(engine: OLIVAPIClient.engineID, sidecar: sidecar,
                                                   apiConfiguration: config) is OLIVAPIClient)
        XCTAssertNil(DictationController.provider(engine: OLIVAPIClient.engineID, sidecar: sidecar, apiConfiguration: nil))
        XCTAssertTrue(DictationController.provider(engine: SidecarClient.defaultEngine, sidecar: sidecar,
                                                   apiConfiguration: config) is SidecarDictationProvider)
        XCTAssertFalse(sidecar._isAliveForTests)
        XCTAssertEqual(DictationController.captureSeconds(for: OLIVAPIClient.engineID), 120)
        XCTAssertEqual(DictationController.captureSeconds(for: SidecarClient.defaultEngine), 600)
        XCTAssertEqual(AudioCapture.sampleLimit(seconds: 120), OLIVAPIClient.maxSamples)
        XCTAssertEqual(AudioCapture.sampleLimit(seconds: 600), AudioCapture.maxCaptureSamples)
    }
}
