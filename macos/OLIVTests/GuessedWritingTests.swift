import XCTest

/// The model is played by the answer it will write: it agrees with a guess as
/// far as the guess is that answer.
final class GuessedWritingTests: XCTestCase {
    private func write(_ answer: [Int], from draft: [Int]) -> (written: [Int], reads: Int) {
        var place = GuessedWriting.Place(draft), written = [Int](), reads = 0
        while written.count < answer.count {
            let rest = answer[written.count...], agreed = zip(place.guess, rest.dropLast()).prefix { $0 == $1 }.count
            let own = rest.prefix(agreed + 1)
            written += own
            reads += 1
            place.wrote(agreed, then: own.last!)
        }
        return (written, reads)
    }

    func testTheDraftUnchangedIsWrittenInFullReads() {
        let draft = Array(100..<164)
        XCTAssertEqual(write(draft, from: draft).reads, 2)
        XCTAssertEqual(write(draft, from: draft).written, draft)
    }

    func testTheAnswerIsFollowedPastChangedLeftOutAndAddedWords() {
        let draft = Array(100..<160)
        var answer = draft
        answer.replaceSubrange(10..<13, with: [1])          // three words became one
        answer.removeSubrange(20..<24)                      // four left out
        answer.insert(contentsOf: [2, 3], at: 40)           // two added
        let result = write(answer, from: draft)
        XCTAssertEqual(result.written, answer)
        XCTAssertLessThan(result.reads, 13)
    }

    func testAnAnswerThatIsNotTheDraftOrOutlastsIt() {
        XCTAssertEqual(write(Array(1...20), from: [50, 51]).written, Array(1...20))
        XCTAssertEqual(write([7, 8, 9], from: []).written, [7, 8, 9])
        XCTAssertEqual(write([50, 51, 1, 2], from: [50, 51]).written, [50, 51, 1, 2])
    }
}
