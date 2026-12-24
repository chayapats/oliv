import XCTest
@testable import OLIV

final class VoiceProcessingFailuresTests: XCTestCase {
    func testFailedRouteSurvivesRelaunchButDeviceAndOSChangesRetry() {
        let suite = "oliv-test-voice-failures-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let route = VoiceProcessingFailures.route(inputUID: "mic", outputUID: "speaker", system: "27.2")
        VoiceProcessingFailures(defaults: defaults, macOS: 26).remember(route)
        let relaunched = VoiceProcessingFailures(defaults: defaults, macOS: 26)
        XCTAssertTrue(relaunched.contains(route))
        for newRoute in [
            VoiceProcessingFailures.route(inputUID: "other-mic", outputUID: "speaker", system: "27.2"),
            VoiceProcessingFailures.route(inputUID: "mic", outputUID: "headphones", system: "27.2"),
            VoiceProcessingFailures.route(inputUID: "mic", outputUID: "speaker", system: "27.3")
        ] { XCTAssertFalse(relaunched.contains(newRoute)) }
        relaunched.reset()
        XCTAssertFalse(VoiceProcessingFailures(defaults: defaults, macOS: 26).contains(route))
    }

    /// macOS 27: nobody pays for a first attempt they did not ask for, and an
    /// attempt that failed counts there like anywhere else.
    func testMacOS27WaitsToBeAsked() {
        let suite = "oliv-test-voice-failures-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(VoiceProcessingFailures(defaults: defaults, macOS: 26).contains("route"))
        XCTAssertTrue(VoiceProcessingFailures(defaults: defaults, macOS: 27).contains("route"))
        XCTAssertTrue(VoiceProcessingFailures(defaults: defaults, macOS: 28).contains("route"))

        VoiceProcessingFailures(defaults: defaults, macOS: 27).reset()
        let asked = VoiceProcessingFailures(defaults: defaults, macOS: 27)
        XCTAssertFalse(asked.contains("route"), "asked for in Settings, and remembered after a restart")
        asked.remember("route")
        XCTAssertTrue(VoiceProcessingFailures(defaults: defaults, macOS: 27).contains("route"))
        XCTAssertFalse(VoiceProcessingFailures(defaults: defaults, macOS: 27).contains("another route"))
    }

    func testCancelledAndTransientOpensDoNotDisableAEC() {
        for error in [AudioCapture.CaptureError.startCancelled, .routeChangedWhileOpening] {
            XCTAssertFalse(AudioCapture.shouldDistrustAfterFailedOpen(backend: .voiceProcessing, error: error))
        }
    }

    func testExplicitRetryClearsBothPersistentAndInMemoryFailures() {
        let failures = VoiceProcessingFailures()
        failures.remember("failed-route")
        let audio = AudioCapture(voiceFailures: failures)
        audio.voiceProcessingDistrusted = true
        audio.retryVoiceProcessing()
        XCTAssertFalse(audio.voiceProcessingDistrusted)
        XCTAssertFalse(failures.contains("failed-route"))
    }

    func testCancelledStartDoesNotAccessMicrophoneOrArmCapture() {
        let audio = AudioCapture()
        XCTAssertThrowsError(try audio.start(shouldContinue: { false })) { error in
            guard case AudioCapture.CaptureError.startCancelled = error else {
                return XCTFail("expected cancellation")
            }
        }
        XCTAssertFalse(audio.isRunning)
    }
}
