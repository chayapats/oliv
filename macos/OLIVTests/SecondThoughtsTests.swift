import XCTest

/// Where the polisher's answer differs from the draft (no model needed).
final class SecondThoughtsTests: XCTestCase {
    private typealias Change = SecondThoughts.Change

    func testChangesNameBothSides() {
        XCTAssertEqual(SecondThoughts.changes([1, 2, 3], [1, 2, 3]), [])
        XCTAssertEqual(SecondThoughts.changes([1, 2, 3, 4], [1, 9, 8, 3, 4]), [Change(draft: 1..<2, answer: 1..<3)])
        XCTAssertEqual(SecondThoughts.changes([1, 2, 3], [1, 3]), [Change(draft: 1..<2, answer: 1..<1)])
        XCTAssertEqual(SecondThoughts.changes([1, 3], [1, 2, 3]), [Change(draft: 1..<1, answer: 1..<2)])
        XCTAssertEqual(SecondThoughts.changes([], [5]), [Change(draft: 0..<0, answer: 0..<1)])
    }

    func testChangesAroundOneSharedTokenAreOne() {
        XCTAssertEqual(SecondThoughts.changes([1, 2, 7, 3, 4, 5], [1, 8, 7, 9, 4, 5]), [Change(draft: 1..<4, answer: 1..<4)])
        XCTAssertEqual(SecondThoughts.changes([1, 2, 7, 6, 3, 4, 5], [1, 8, 7, 6, 9, 4, 5]).count, 2)
    }

    /// Putting every draft stretch back gives the draft, whatever the lists are.
    func testPuttingAllBackGivesTheDraft() {
        var seed = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let draft = (0..<Int.random(in: 0...20, using: &seed)).map { _ in Int.random(in: 0...6, using: &seed) }
            var answer = (0..<Int.random(in: 0...20, using: &seed)).map { _ in Int.random(in: 0...6, using: &seed) }
            for change in SecondThoughts.changes(draft, answer).reversed() { answer.replaceSubrange(change.answer, with: draft[change.draft]) }
            XCTAssertEqual(answer, draft)
        }
    }

    func testOnlyLettersAndDigitsAreWeighed() {
        XCTAssertEqual(SecondThoughts.bare(" Check-in, "), "checkin")
        XCTAssertEqual(SecondThoughts.bare("น้ำ ที่"), "น้ำที่")
        XCTAssertNotEqual(SecondThoughts.bare("ไม้"), SecondThoughts.bare("ไม่"))
    }

    func testFillersAndRepetitionMarksAreTheModelsToChange() {
        XCTAssertTrue(SecondThoughts.wanted(from: " เอ่อ", to: ""))
        XCTAssertTrue(SecondThoughts.wanted(from: " มาก", to: " ๆ"))
        XCTAssertTrue(SecondThoughts.wanted(from: "line", to: "LINE "))
        XCTAssertFalse(SecondThoughts.wanted(from: "โน้ต", to: "node"))
        XCTAssertFalse(SecondThoughts.wanted(from: "ครับ", to: ""))
    }
}
