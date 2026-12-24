// Coming over from OLIV 0.2.2. `Fixtures/defaults-0.2.2.plist` is a settings
// domain that the code of 0.2.2 wrote, with every setting changed from its
// default; nobody may lose one.

import XCTest
@testable import OLIV

@MainActor
final class CarryOverTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suite = "oliv.carry.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "defaults-0.2.2", withExtension: "plist"))
        let domain = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        defaults.setPersistentDomain(try XCTUnwrap(domain as? [String: Any]), forName: suite)
    }
    override func tearDownWithError() throws { defaults.removePersistentDomain(forName: suite) }

    private func load() -> OLIVSettings {
        let keychain = InMemoryKeychain()
        keychain.set("example-key", forAccount: KeychainStore.olivAPIAccount)
        return OLIVSettings(defaults: defaults, keychain: keychain)
    }

    func testEverySettingComesOver() {
        // The second time as well: loading must not wear anything out.
        for settings in [load(), load()] {
            XCTAssertEqual(settings.hotkeyChord.displayName, "Left Control + Left Option")
            XCTAssertEqual(settings.hotkeySecondaryChord?.displayName, "F19")
            XCTAssertEqual(settings.undoHotkeyChord, .defaultUndo)
            XCTAssertEqual(settings.verbatimApps, ["com.apple.terminal"])
            XCTAssertEqual(settings.micDevice, "BuiltInMicrophoneDevice")
            XCTAssertFalse(settings.echoCancellation)
            XCTAssertFalse(settings.duckOtherAudio)
            XCTAssertTrue(settings.cleanupEnabled)
            XCTAssertFalse(settings.removeFillers)
            XCTAssertTrue(settings.formatCommands)
            XCTAssertFalse(settings.thaiFormat)
            XCTAssertFalse(settings.showRecordingIndicator)
            XCTAssertFalse(settings.historyEnabled)
            XCTAssertTrue(settings.dictionaryAutoLearn)
            XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["OLIV", "Kubernetes", "team@example.com", "Grafana"])
            XCTAssertEqual(settings.dictionaryEntries.map(\.correction), [nil, nil, "เมลงาน", "กราฟาน่า"])
            XCTAssertEqual(settings.dictionaryEntries.map(\.starred), [true, false, false, false])
            XCTAssertEqual(settings.legacySnippets, ["ลายเซ็น": "  ขอบคุณครับ\n"])
            XCTAssertEqual(settings.olivAPIURL, "https://oliv.example.com")
            XCTAssertEqual(settings.olivAPITimeout, 60)
            XCTAssertNotNil(settings.olivAPIConfiguration)
            XCTAssertEqual(settings.place, .thisMac, "Pathumma ran on this Mac")
        }
    }

    func testEveryOldEngineHasAPlace() {
        for engine in ["typhoon-turbo-mlx", "pathumma-mlx", "mlx-large-v3", "groq-large-v3", "openspeech-int8",
                       "lomasub-w10s2-int8", "oliv-typhoon-bi-v2", ""] {
            defaults.set(engine, forKey: "oliv.engine")
            XCTAssertEqual(load().place, .thisMac, engine)
            XCTAssertEqual(load().engineID, SidecarClient.defaultEngine, engine)
        }
        defaults.removeObject(forKey: "oliv.engine")
        XCTAssertEqual(load().place, .thisMac)

        defaults.set("oliv-api", forKey: "oliv.engine")
        let server = load()
        XCTAssertEqual(server.place, .server)
        XCTAssertEqual(server.olivAPIConfiguration?.apiKey, "example-key")
        // Without its key it asks for one; it does not start to record here.
        XCTAssertEqual(OLIVSettings(defaults: defaults, keychain: InMemoryKeychain()).place, .server)
    }
}
