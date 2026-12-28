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
        // The worker's own limits in oliv-sidecar for a part of a recording:
        // `stt_timeout` for the speech, then `patience` for the polisher.
        func worker(_ seconds: Double) -> Double { 30 + max(0, seconds - 20) + 12 }
        for seconds in [0.0, 20, 28] {
            XCTAssertGreaterThan(SidecarClient.dictateTimeout(audioSeconds: seconds), worker(seconds), "\(seconds) s in one")
        }
        for seconds in [28.1, 40, 51.5, 129, 300, 600] {
            // `parts` in oliv-text: from 12 to 28 s, and what is left.
            for part in [12.0, 20, 28] {
                var needed = 0.0, left = seconds
                while left > 28 { needed += worker(part); left -= part }
                // Where two parts meet the text can be written once more (`mend`).
                needed += worker(left) + 4 * ((seconds - left) / part).rounded()
                XCTAssertGreaterThan(SidecarClient.dictateTimeout(audioSeconds: seconds), needed, "\(seconds) s in parts of \(part) s")
            }
        }
    }
}
