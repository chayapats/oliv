import XCTest
@testable import OLIV

/// macOS tells a running OLIV "no" for as long as it runs, also after the
/// switch is on. So a fresh OLIV is asked, and OLIV opens itself again once.
@MainActor
final class PermissionsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "com.oliv.tests.permissions"
    /// What the running OLIV sees, and which switches are really on.
    private var mine: [PermissionKind: PermissionStatus] = [:]
    private var on: Set<PermissionKind>? = []
    private var looks = 0
    private var restarts = 0

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func model(pause: TimeInterval = 0, reopens: Bool = true) -> PermissionsModel {
        let access = PermissionAccess(mine: { self.mine }, now: { done in self.looks += 1; done(self.on) })
        let model = PermissionsModel(access: access, defaults: defaults, every: 0, pause: pause)
        model.reopen = { self.restarts += 1; return reopens }
        return model
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }

    func testTheOrderLeavesOneRestartForTheEnd() {
        XCTAssertEqual(PermissionKind.firstRunOrder, [.microphone, .accessibility, .inputMonitoring])
        XCTAssertEqual(Set(PermissionKind.firstRunOrder), Set(PermissionKind.allCases))
    }

    func testASwitchThatThisOLIVCannotSeeIsSeenAndUsedAfterOneRestart() async throws {
        mine = [.microphone: .notDetermined, .accessibility: .denied, .inputMonitoring: .denied]
        let first = model()
        XCTAssertEqual(first.next, .microphone)
        XCTAssertEqual(first.asked, [], "nothing is asked at launch")

        mine[.microphone] = .granted
        first.refresh()
        XCTAssertEqual(first.next, .accessibility)

        on = [.accessibility]                 // this process still says "no"
        first.refresh()
        XCTAssertTrue(first.accessibility.isGranted)
        XCTAssertEqual(first.next, .inputMonitoring)
        XCTAssertFalse(first.reopening, "one is missing, so not yet")

        on = [.accessibility, .inputMonitoring]
        first.refresh()
        XCTAssertEqual(first.missing, [])
        XCTAssertTrue(first.reopening)
        XCTAssertFalse(first.allGranted, "this OLIV cannot use them")
        try await settle()
        XCTAssertEqual(restarts, 1)

        mine = [.microphone: .granted, .accessibility: .granted, .inputMonitoring: .granted]
        looks = 0
        let second = model()
        try await settle()
        XCTAssertTrue(second.allGranted)
        XCTAssertEqual([looks, restarts], [0, 1], "nothing to look for and nothing to open again for")
    }

    func testNoSecondRestartForWhatTheFirstDidNotHelp() async throws {
        mine = [.microphone: .granted, .accessibility: .denied, .inputMonitoring: .granted]
        on = [.accessibility, .inputMonitoring]
        let first = model()
        try await settle()
        XCTAssertTrue(first.reopening)
        XCTAssertEqual(restarts, 1)

        let second = model()                  // still "no" for itself
        try await settle()
        XCTAssertEqual(second.missing, [.accessibility], "says what is true instead of restarting for ever")
        XCTAssertEqual(restarts, 1)
    }

    func testARestartThatCannotBeNowIsTriedAgain() async throws {
        mine = [.microphone: .granted, .accessibility: .granted, .inputMonitoring: .denied]
        on = [.accessibility, .inputMonitoring]
        let busy = model(pause: 0.02, reopens: false)
        try await settle()
        XCTAssertTrue(busy.reopening)
        XCTAssertGreaterThan(restarts, 1)
        XCTAssertNil(defaults.stringArray(forKey: PermissionsModel.reopenedKey))
        on = [.accessibility]                 // switched off again: no restart any more
        busy.refresh()
        XCTAssertFalse(busy.reopening)
        let before = restarts
        try await settle()
        XCTAssertEqual(restarts, before)
    }

    func testAFailedLookChangesNothing() {
        mine = [.microphone: .granted, .accessibility: .denied, .inputMonitoring: .denied]
        on = [.accessibility]
        let model = model()
        XCTAssertEqual(model.missing, [.inputMonitoring])
        on = nil
        model.refresh()
        XCTAssertEqual(model.missing, [.inputMonitoring])
    }

    func testWhatAFreshOLIVSays() {
        XCTAssertEqual(PermissionProbe.read("inputMonitoring accessibility\n"), [.inputMonitoring, .accessibility])
        XCTAssertEqual(PermissionProbe.read("\n"), [])
        XCTAssertEqual(PermissionProbe.read("something else"), [])
    }

    func testWhoeverComesFromAnOlderOLIVWasAskedBefore() {
        mine = [.microphone: .granted, .accessibility: .denied, .inputMonitoring: .granted]
        defaults.set("new", forKey: LaunchHistory.firstRunKey)
        XCTAssertEqual(model().asked, [])
        defaults.set("old", forKey: LaunchHistory.firstRunKey)
        XCTAssertEqual(model().asked, PermissionKind.switches)
        defaults.removeObject(forKey: LaunchHistory.firstRunKey)
        defaults.set(["accessibility"], forKey: PermissionsModel.askedKey)
        XCTAssertEqual(model().asked, [.accessibility])
    }
}
