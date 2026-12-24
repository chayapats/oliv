// LastDictationStats.summary — "1.4s · 38 chars" in the diagnostics report.
// Total = stt + cleanup, one decimal.

import XCTest
@testable import OLIV

final class LastDictationStatsTests: XCTestCase {
    func testSummarySumsSttAndCleanupToOneDecimal() {
        let stats = LastDictationStats(chars: 38, sttSeconds: 0.9, cleanupSeconds: 0.5)
        XCTAssertEqual(stats.summary, "1.4s · 38 chars")
    }

    func testSummaryRoundsToNearestDecimal() {
        let stats = LastDictationStats(chars: 120, sttSeconds: 1.0, cleanupSeconds: 0.26)
        XCTAssertEqual(stats.summary, "1.3s · 120 chars")
    }

    func testSummarySubSecondKeepsLeadingZero() {
        let stats = LastDictationStats(chars: 5, sttSeconds: 0.3, cleanupSeconds: 0.2)
        XCTAssertEqual(stats.summary, "0.5s · 5 chars")
    }

    func testSummaryZeroCleanupWhenDisabled() {
        let stats = LastDictationStats(chars: 42, sttSeconds: 2.0, cleanupSeconds: 0.0)
        XCTAssertEqual(stats.summary, "2.0s · 42 chars")
    }
}
