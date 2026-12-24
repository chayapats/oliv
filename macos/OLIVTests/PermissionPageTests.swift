// The page that asks for the three permissions: what it says in every state,
// and that no state leaves somebody without a next step.

import AppKit
import SwiftUI
import XCTest
@testable import OLIV

@MainActor
final class PermissionPageTests: XCTestCase {
    func testTheBoxFirstThenTheSwitch() {
        // The microphone's box has the answer in it, and comes back until there is one.
        XCTAssertEqual(PermissionHelp(.microphone, status: .notDetermined, asked: false), .box)
        XCTAssertEqual(PermissionHelp(.microphone, status: .notDetermined, asked: true), .box)
        XCTAssertEqual(PermissionHelp(.microphone, status: .denied, asked: true), .toggle)
        // The other two come once, and only lead to System Settings.
        for kind in PermissionKind.switches {
            XCTAssertEqual(PermissionHelp(kind, status: .denied, asked: false), .box)
            XCTAssertEqual(PermissionHelp(kind, status: .denied, asked: true), .toggle)
        }
    }

    func testTheButtonSaysWhatItDoesAndTheTextWhatToLookFor() {
        XCTAssertEqual(PermissionHelp.box.button, "Allow")
        XCTAssertEqual(PermissionHelp.toggle.button, "Open System Settings")
        for kind in PermissionKind.allCases {
            XCTAssertTrue(PermissionHelp.box.text(kind).contains(PermissionHelp.buttonInBox(kind)), "\(kind)")
            XCTAssertTrue(PermissionHelp.toggle.text(kind).contains("“\(kind.titleInSettings())”"), "\(kind)")
        }
        // Only for Input Monitoring does macOS want OLIV opened again.
        XCTAssertEqual(PermissionKind.allCases.filter { PermissionHelp.toggle.note($0)?.contains(SettingsNames.quitAndReopen) == true },
                       [.inputMonitoring])
    }

    func testWhileOLIVOpensAgainNothingSaysReady() {
        let state = HomeState.current(missing: [], reopening: true, place: .thisMac, model: .ready, serverHost: nil,
                                      serverSet: false, serverUnreachable: false, listening: true)
        XCTAssertEqual(state, .reopening)
        XCTAssertFalse(state.works)
        XCTAssertNotEqual(state.symbolName, HomeState.ready.symbolName)
        XCTAssertEqual(state.action(total: 0)?.action, .reopen)
        XCTAssertFalse(state.detail(total: 0)?.isEmpty ?? true)
        XCTAssertTrue(state.mood.isHappy)
        XCTAssertFalse(MenuContentView.statusLine(.idle, state, key: .default).contains("Ready"))
        // Also in the middle of a download: that goes on afterwards.
        XCTAssertEqual(HomeState.current(missing: [], reopening: true, place: .thisMac, model: .downloading(received: 1, total: 2),
                                         serverHost: nil, serverSet: false, serverUnreachable: false, listening: true), .reopening)
    }

    /// Five of the states, from the first question to the restart: each looks
    /// different, so nobody wonders whether a press did anything.
    func testEveryStateLooksDifferent() throws {
        let states: [PermissionsModel] = [
            .init(microphone: .notDetermined, inputMonitoring: .denied, accessibility: .denied),
            .init(microphone: .notDetermined, inputMonitoring: .denied, accessibility: .denied, asked: [.microphone]),
            .init(microphone: .denied, inputMonitoring: .denied, accessibility: .denied, asked: [.microphone]),
            .init(microphone: .granted, inputMonitoring: .denied, accessibility: .denied),
            .init(microphone: .granted, inputMonitoring: .denied, accessibility: .denied, asked: [.accessibility]),
        ]
        let pictures = try states.map { permissions -> Data in
            let kind = try XCTUnwrap(permissions.next)
            return try XCTUnwrap(MascotTests.pictures(PermissionGuide(kind: kind).environmentObject(permissions)
                .environment(\.stillPictures, true), size: NSSize(width: 380, height: 260), count: 1).first)
        }
        XCTAssertEqual(Set(pictures).count, states.count)
    }

    /// The switch slides on once. After that, and with Reduce Motion, all is still.
    func testThePictureMovesOnce() throws {
        let size = NSSize(width: 300, height: 130)
        let picture = PermissionPicture(kind: .inputMonitoring, help: .toggle)
        let moving = try MascotTests.pictures(picture, size: size)
        XCTAssertGreaterThan(Set(moving).count, 1)
        XCTAssertEqual(Set(moving.suffix(8)).count, 1)
        let still = try MascotTests.pictures(picture.environment(\._accessibilityReduceMotion, true), size: size)
        XCTAssertEqual(Set(still).count, 1)
        XCTAssertEqual(still.last, moving.last, "with the switch on")
    }
}

final class SettingsNamesTests: XCTestCase {
    private func table(_ content: Any) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).loctable")
        try PropertyListSerialization.data(fromPropertyList: content, format: .binary, options: 0).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    func testNamesAreReadInTheLanguageOfTheMac() throws {
        let file = try table(["LocProvenance": ["ACCESSIBILITY": 2], "en": ["ACCESSIBILITY": "Device Control", "EMPTY": ""],
                              "th": ["ACCESSIBILITY": "การควบคุมอุปกรณ์"], "zh_CN": ["ACCESSIBILITY": "设备控制"]])
        func name(_ languages: String...) -> String? { SettingsNames.read(file, preferring: languages)["ACCESSIBILITY"] }
        XCTAssertEqual(name("th-TH", "en-TH"), "การควบคุมอุปกรณ์")
        XCTAssertEqual(name("en-GB"), "Device Control")
        XCTAssertEqual(name("zh-Hans-TH"), "设备控制")
        XCTAssertNil(SettingsNames.read(file, preferring: ["en"])["EMPTY"])
    }

    func testAnotherMacOSFallsBackToOurOwnNames() throws {
        XCTAssertEqual(SettingsNames.read(URL(fileURLWithPath: "/nowhere.loctable"), preferring: ["en"]), [:])
        XCTAssertEqual(SettingsNames.read(try table(["a list"]), preferring: ["en"]), [:])
        for kind in PermissionKind.allCases { XCTAssertFalse(kind.titleInSettings().isEmpty) }
    }

    /// The path in a sentence ends with the name of today.
    func testThePathEndsWithTheNameOfToday() {
        XCTAssertEqual(SystemPath.accessibility.text(.english, list: "Device Control and Data Access"),
                       "System Settings › Privacy & Security › Device Control and Data Access")
        XCTAssertEqual(SystemPath.accessibility.text(.english, list: nil), "System Settings › Privacy & Security › Accessibility")
        XCTAssertTrue(SystemPath.accessibility.text(.thai, list: "การควบคุมอุปกรณ์").hasSuffix("› การควบคุมอุปกรณ์"))
    }
}
