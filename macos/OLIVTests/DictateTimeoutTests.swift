import XCTest
@testable import OLIV

/// How long the app waits for one utterance before it gives up on it.
final class DictateTimeoutTests: XCTestCase {
    func testShortDictationsKeepThirtySeconds() {
        for seconds in [0.0, 5, 20] {
            XCTAssertEqual(SidecarClient.dictateTimeout(audioSeconds: seconds), 30)
        }
    }

    func testALongRecordingIsGivenLongerThanTheWorkerNeeds() {
        // The worker's own limit for one decode (`stt_timeout`, oliv-sidecar).
        func worker(_ seconds: Double) -> Double { 30 + max(0, seconds - 20) }
        for seconds in [30.0, 51.5, 129, 300, 600] {
            let app = SidecarClient.dictateTimeout(audioSeconds: seconds)
            XCTAssertGreaterThan(app, worker(seconds), "\(seconds) s of audio")
        }
        XCTAssertEqual(SidecarClient.dictateTimeout(audioSeconds: 129), 193.5)
        // The longest recording, 10 minutes.
        XCTAssertEqual(SidecarClient.dictateTimeout(audioSeconds: 600), 900)
    }
}
