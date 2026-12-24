import XCTest
@testable import OLIV

/// How long the app waits for one utterance before it gives up on it.
final class DictateTimeoutTests: XCTestCase {
    func testShortDictationsAreGivenFortyFiveSeconds() {
        for seconds in [0.0, 5, 20] {
            XCTAssertEqual(SidecarClient.dictateTimeout(audioSeconds: seconds), 45)
        }
    }

    func testALongRecordingIsGivenLongerThanTheWorkerNeeds() {
        // The worker's own limits in oliv-sidecar: `stt_timeout` for the speech,
        // then `patience` for the polisher.
        func worker(_ seconds: Double) -> Double { 30 + max(0, seconds - 20) + 12 }
        for seconds in [0.0, 20, 30, 51.5, 129, 300, 600] {
            let app = SidecarClient.dictateTimeout(audioSeconds: seconds)
            XCTAssertGreaterThan(app, worker(seconds), "\(seconds) s of audio")
        }
        XCTAssertEqual(SidecarClient.dictateTimeout(audioSeconds: 129), 208.5)
        // The longest recording, 10 minutes.
        XCTAssertEqual(SidecarClient.dictateTimeout(audioSeconds: 600), 915)
    }
}
