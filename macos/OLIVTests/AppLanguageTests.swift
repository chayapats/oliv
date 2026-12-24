import XCTest
@testable import OLIV

/// English until the user picks Thai; what they pick, here or in System
/// Settings, stays.
@MainActor
final class AppLanguageTests: XCTestCase {
    private var domain: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        domain = "oliv.tests.language.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
    }

    override func tearDownWithError() throws { defaults.removePersistentDomain(forName: domain) }

    private var stored: [String]? { defaults.persistentDomain(forName: domain)?[AppLanguage.key] as? [String] }

    func testEnglishOnAMacInAnyLanguage() {
        AppLanguage.applyDefault(defaults: defaults, domain: domain)
        XCTAssertEqual(stored, ["en"])
    }

    func testTheUsersChoiceStays() {
        AppLanguage.thai.choose(reopenAt: .settings, defaults: defaults)
        AppLanguage.applyDefault(defaults: defaults, domain: domain)
        XCTAssertEqual(stored, ["th"])
    }

    func testOpensAgainOnTheSamePageOnce() {
        XCTAssertNil(AppLanguage.pageToReopen(defaults: defaults))
        AppLanguage.thai.choose(reopenAt: .words, defaults: defaults)
        XCTAssertEqual(AppLanguage.pageToReopen(defaults: defaults), .words)
        XCTAssertNil(AppLanguage.pageToReopen(defaults: defaults))
    }

    /// Setting the language must not make a new Mac look like one with OLIV 0.2.
    func testANewMacIsStillANewMac() {
        AppLanguage.applyDefault(defaults: defaults, domain: domain)
        XCTAssertEqual(LaunchHistory(defaults: defaults, version: "0.3.0").arrival, .fresh)
    }

    /// The way to a page is written as System Settings writes it on this Mac.
    func testPathsInSystemSettingsAreInTheMacsLanguage() {
        let paths = [SystemPath.accessibility, .localNetwork, .loginItems]
        XCTAssertEqual(paths.map { $0.text(.english, list: nil) }, ["System Settings › Privacy & Security › Accessibility",
                                                         "System Settings › Privacy & Security › Local Network",
                                                         "System Settings › General › Login Items"])
        XCTAssertEqual(paths.map { $0.text(.thai, list: nil) }, ["การตั้งค่าระบบ › ความเป็นส่วนตัวและความปลอดภัย › การช่วยการเข้าถึง",
                                                      "การตั้งค่าระบบ › ความเป็นส่วนตัวและความปลอดภัย › เครือข่ายในพื้นที่",
                                                      "การตั้งค่าระบบ › ทั่วไป › รายการเข้าสู่ระบบ"])
    }
}
