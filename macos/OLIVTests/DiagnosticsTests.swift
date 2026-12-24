// Diagnostics.report — the pure builder behind the menu's "Copy Diagnostics"
// (0.1.5). Everything is injected as plain values, so the report is fully
// deterministic here; AppDelegate's assembly + pasteboard glue stays untested
// per repo convention. No key is a parameter, so none can leak into a report,
// and no path in it names the account.

import XCTest
@testable import OLIV

final class DiagnosticsTests: XCTestCase {
    func testAPIDiagnosticsDescribeRemoteReadinessWithoutCredentials() {
        let report = Diagnostics.report(
            appVersion: "dev", build: "1", macOSVersion: "test",
            engineID: OLIVAPIClient.engineID, hotkeyID: "right_option",
            cleanupEnabled: true, removeFillers: true, formatCommands: false,
            thaiFormat: true, echoCancellation: true, duckOtherAudio: true,
            microphone: .granted, inputMonitoring: .granted,
            accessibility: .granted, model: .missing, modelFolder: "/models", lastDictation: nil,
            olivAPIEnabled: true)
        XCTAssertTrue(report.contains("OLIV API: on"))
        XCTAssertFalse(report.contains("Authorization"))
        XCTAssertFalse(report.contains("https://"))
    }

    /// Fixed inputs → the exact report, pinning layout + every field.
    func testReportFullLayout() {
        let report = Diagnostics.report(
            appVersion: "0.1.5", build: "10", macOSVersion: "Version 15.5 (Build 24F74)",
            engineID: "oliv-typhoon-bi-v2", hotkeyID: "right_option",
            cleanupEnabled: true, removeFillers: true, formatCommands: false,
            thaiFormat: true,
            echoCancellation: true, duckOtherAudio: true,
            microphone: .granted, inputMonitoring: .denied, accessibility: .notDetermined,
            model: .paused(received: 1_250_000_000, total: 4_003_594_557),
            modelFolder: "/Users/ann/Library/Application Support/OLIV/models",
            lastDictation: nil, home: "/Users/ann")

        XCTAssertEqual(report, """
        OLIV Diagnostics
        App: OLIV 0.1.5 (build 10)
        macOS: Version 15.5 (Build 24F74)
        Engine: On-device · OLIV X1
        Hotkey: right_option
        Cleanup: on
        Remove fillers: on
        Format commands: off
        Thai format: on
        Echo cancellation: on
        Lower other audio: on
        Permissions:
        - Microphone: granted
        - Input Monitoring: denied
        - Accessibility: not determined
        Model: OLIV X1, download paused, 1.25 GB of 4.00 GB
        Model folder: ~/Library/Application Support/OLIV/models
        Last dictation: none
        """)
    }

    func testReportSaysWhyTheModelCannotStart() {
        let report = Diagnostics.report(
            appVersion: "0.3.0", build: "23", macOSVersion: "x", engineID: "e", hotkeyID: "h",
            cleanupEnabled: true, removeFillers: true, formatCommands: true, thaiFormat: true,
            echoCancellation: true, duckOtherAudio: true,
            microphone: .granted, inputMonitoring: .granted, accessibility: .granted,
            model: .ready, modelFolder: "/p",
            cannotStart: "dyld[7]: Library not loaded: @rpath/a.dylib, /Users/ann/OLIV.app",
            lastDictation: nil, home: "/Users/ann")
        XCTAssertTrue(report.contains("""
        Model: OLIV X1, ready
        Model folder: /p
        OLIV X1 cannot start: dyld[7]: Library not loaded: @rpath/a.dylib, ~/OLIV.app
        """), report)
    }

    /// People paste the report into public issues: no path may name them.
    func testNoPathNamesTheAccount() {
        func shown(_ text: String) -> String { Diagnostics.withoutAccountName(text, home: "/Users/ann") }
        XCTAssertEqual(shown("/Users/ann"), "~")
        XCTAssertEqual(shown("Model folder: /Users/ann/Library/OLIV\nx (/Users/ann)"), "Model folder: ~/Library/OLIV\nx (~)")
        XCTAssertEqual(shown("/Users/anna/models"), "/Users/…/models", "another account, not ours with a longer name")
        XCTAssertEqual(shown("/Volumes/Models/oliv, /Users/Shared/oliv"), "/Volumes/Models/oliv, /Users/Shared/oliv")
        // A home folder elsewhere, with characters that mean something in a pattern.
        XCTAssertEqual(Diagnostics.withoutAccountName("/Volumes/a+b (1)/ann/x", home: "/Volumes/a+b (1)/ann"), "~/x")
    }

    func testReportIncludesLastDictationStatsWhenPresent() {
        let report = Diagnostics.report(
            appVersion: "0.1.5", build: "10", macOSVersion: "x",
            engineID: "e", hotkeyID: "h",
            cleanupEnabled: false, removeFillers: false, formatCommands: true,
            thaiFormat: false,
            echoCancellation: true, duckOtherAudio: true,
            microphone: .denied, inputMonitoring: .denied, accessibility: .denied,
            model: .ready, modelFolder: "/p",
            lastDictation: LastDictationStats(chars: 38, sttSeconds: 0.9, cleanupSeconds: 0.5,
                                             microphoneStartupSeconds: 0.083, captureBackend: "hal"))
        XCTAssertTrue(report.contains("Last dictation: 1.4s · 38 chars"))
        XCTAssertTrue(report.contains("Last microphone startup: 83ms"))
        XCTAssertTrue(report.contains("Last capture backend: hal"))
        XCTAssertTrue(report.contains("Cleanup: off"))
        XCTAssertTrue(report.contains("Format commands: on"))
        XCTAssertTrue(report.contains("Thai format: off"))
    }
}
