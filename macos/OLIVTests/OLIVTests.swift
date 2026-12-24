// OLIV unit tests. W3-T1 seeds the target so `xcodebuild test` is wired
// from day one; W3-T2 fills it with the ported hotkey state-machine, audio
// bounded-stop, and clipboard round-trip suites.

import XCTest
@testable import OLIV

final class DictationStatusTests: XCTestCase {
    /// Every status must have a distinct menu-bar symbol — the icon is the
    /// only always-visible recording indicator, so two states sharing a
    /// symbol would make one of them invisible to the user.
    func testStatusSymbolsAreDistinct() {
        let all: [DictationStatus] = [.idle, .recording, .processing]
        let symbols = Set(all.map(\.symbolName))
        XCTAssertEqual(symbols.count, all.count)
    }
}
