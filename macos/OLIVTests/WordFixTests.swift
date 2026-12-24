// "Fix a word" on Home: which word was changed, and what is worth remembering.
// All sentences are made up.

import XCTest
@testable import OLIV

final class WordFixTests: XCTestCase {
    private typealias Change = WordFix.Change

    private func change(_ old: String, _ new: String) -> [String] {
        WordFix.changes(from: old, to: new).map { "\($0.heard)→\($0.word)" }
    }

    func testFindsTheWordInThaiWithoutSpaces() {
        // The Thai splitter breaks an unknown word in odd places and takes a
        // letter of the word before it along (ที·มกรา·ฟา·น่า).
        XCTAssertEqual(change("ประชุมกับทีมกราฟาน่าพรุ่งนี้", "ประชุมกับทีม Grafana พรุ่งนี้"), ["กราฟาน่า→Grafana"])
        XCTAssertEqual(change("ช่วยเช็คดอกเกอร์ให้หน่อย", "ช่วยเช็ค Docker ให้หน่อย"), ["ดอกเกอร์→Docker"])
    }

    /// The splits are written out: which one a Mac gives depends on its
    /// language data, and has changed on one Mac within an hour.
    private func change(split old: String, _ new: String) -> [String] {
        let splits = Dictionary(uniqueKeysWithValues: [old, new].map { text in
            (text.replacingOccurrences(of: "|", with: ""), text.components(separatedBy: "|"))
        })
        return WordFix.changes(from: old.replacingOccurrences(of: "|", with: ""),
                               to: new.replacingOccurrences(of: "|", with: ""),
                               split: { splits[$0]! }).map { "\($0.heard)→\($0.word)" }
    }

    func testAThaiWordThatEitherTextShowsWholeIsNotCut() {
        for (old, new) in [("ไป|ที่|บาง|แก|ตอนเย็น", "ไป|ที่|บางแค|ตอนเย็น"),
                           ("ไป|ที่|บางแก|ตอนเย็น", "ไป|ที่|บาง|แค|ตอนเย็น"),
                           ("ไป|ที่|บางแก|ตอนเย็น", "ไป|ที่|บางแค|ตอนเย็น")] {
            XCTAssertEqual(change(split: old, new), ["บางแก→บางแค"], "\(old) \(new)")
        }
        // Neither knows the place: only the ordinary word is left, and an
        // ordinary word is never replaced later.
        XCTAssertEqual(change(split: "ไป|ที่|บาง|แก|ตอนเย็น", "ไป|ที่|บาง|แค|ตอนเย็น"), ["แก→แค"])
        XCTAssertNil(WordFix.lesson(for: Change(heard: "แก", word: "แค"), everyday: { _ in true }))
    }

    func testTheSplitOfTheMisheardWordDoesNotMatterBesideLatin() {
        for old in ["ประชุม|กับ|ที|มกรา|ฟา|น่า|พรุ่งนี้", "ประชุม|กับ|ทีม|กราฟาน่า|พรุ่งนี้", "ประชุม|กับ|ทีม|กรา|ฟา|น่าพรุ่ง|นี้"] {
            XCTAssertEqual(change(split: old, "ประชุม|กับ|ทีม| |Grafana| |พรุ่งนี้"), ["กราฟาน่า→Grafana"], old)
        }
    }

    func testKnowsWhereASentenceStarts() {
        func starts(_ old: String, _ new: String) -> [Bool] { WordFix.changes(from: old, to: new).map(\.startsSentence) }
        XCTAssertEqual(starts("slag is down", "Slack is down"), [true])
        XCTAssertEqual(starts("it broke. slag is down", "it broke. Slack is down"), [true])
        XCTAssertEqual(starts("check slag now", "check Slack now"), [false])
        XCTAssertEqual(starts("ดูใน slag นะ", "ดูใน Slack นะ"), [false])
    }

    func testFindsTheWordInEnglishAndMixedText() {
        XCTAssertEqual(change("call grafannah tomorrow", "call Grafana tomorrow"), ["grafannah→Grafana"])
        XCTAssertEqual(change("ส่งให้ client ใน slag นะ", "ส่งให้ client ใน Slack นะ"), ["slag→Slack"])
        XCTAssertEqual(change("deploy ขึ้น cooper netties แล้ว", "deploy ขึ้น Kubernetes แล้ว"), ["cooper netties→Kubernetes"])
    }

    func testFindsTwoWords() {
        XCTAssertEqual(change("เปิด grafannah กับ slag ให้หน่อย", "เปิด Grafana กับ Slack ให้หน่อย"),
                       ["grafannah→Grafana", "slag→Slack"])
    }

    func testNothingChangedOrOnlyPunctuation() {
        XCTAssertEqual(change("ส่งไฟล์ให้หน่อย", "ส่งไฟล์ให้หน่อย"), [])
        XCTAssertEqual(change("send it today", "send it today."), [])
        XCTAssertEqual(change("send it today", "send it"), [], "a removed word has nothing to remember")
        XCTAssertEqual(change("", "ใหม่"), [])
    }

    // MARK: What to remember

    /// Everyday words are listed here: the Mac's own lists are not the same everywhere.
    private static let everyday: Set<String> = [
        "slag", "slack", "form", "from", "their", "there", "react", "the", "today", "tomorrow", "ai",
        "ส่งไฟล์ให้หน่อย", "สอง",
    ]

    private func lesson(_ heard: String, _ word: String, startsSentence: Bool = false) -> WordFix.Lesson? {
        WordFix.lesson(for: Change(heard: heard, word: word, startsSentence: startsSentence),
                       everyday: { Self.everyday.contains($0.lowercased()) })
    }

    func testAMisheardNameIsRememberedAsAPair() {
        XCTAssertEqual(lesson("กราฟาน่า", "Grafana"), .pair(heard: "กราฟาน่า", word: "Grafana"))
        XCTAssertEqual(lesson("grafannah", "Grafana"), .pair(heard: "grafannah", word: "Grafana"))
        XCTAssertEqual(lesson("ดอกเกอร์", "Docker"), .pair(heard: "ดอกเกอร์", word: "Docker"))
        XCTAssertEqual(lesson("cooper netties", "Kubernetes")?.word, "Kubernetes")
    }

    func testAnEverydayWordIsNeverReplacedLater() {
        // "slag" is a word of its own: remembering slag→Slack would change
        // other sentences. The spelling alone is safe.
        XCTAssertEqual(lesson("slag", "Slack"), .word("Slack"))
        XCTAssertNil(lesson("slag", "Slack", startsSentence: true), "may just be the word slack")
        XCTAssertNil(lesson("form", "from"))
        XCTAssertNil(lesson("their", "there"))
    }

    func testCapitalsAreASpelling() {
        XCTAssertEqual(lesson("react", "React"), .word("React"))
        XCTAssertEqual(lesson("ai", "AI"), .word("AI"))
        XCTAssertNil(lesson("the", "The"))
        XCTAssertNil(lesson("today", "Today", startsSentence: true))
        XCTAssertEqual(lesson("graphql", "GraphQL", startsSentence: true), .word("GraphQL"))
    }

    func testARewrittenSentenceTeachesNothing() {
        XCTAssertNil(lesson("ส่งไฟล์ให้หน่อย", "ส่ง ไฟล์ ให้ หน่อย"), "only spaces")
        XCTAssertNil(lesson(String(repeating: "ก", count: 41), "Grafana"))
        XCTAssertNil(lesson("today", "tomorrow"), "another ordinary word, meant differently")
        XCTAssertNil(lesson("สอง", "2"))
    }

    // MARK: Learning and undoing

    @MainActor
    private func makeSettings() throws -> OLIVSettings {
        let suite = "oliv.tests.wordfix.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return OLIVSettings(defaults: defaults, keychain: InMemoryKeychain())
    }

    @MainActor
    func testLearnsThroughTheDictionaryAndUndoTakesItBack() throws {
        let settings = try makeSettings()
        let learned = WordFix.learn(from: "ประชุมกับทีมกราฟาน่าพรุ่งนี้", to: "ประชุมกับทีม Grafana พรุ่งนี้", in: settings)
        XCTAssertEqual(learned.map(\.entry.word), ["Grafana"])
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["Grafana"])
        XCTAssertEqual(settings.dictionaryEntries.first?.correction, "กราฟาน่า")
        XCTAssertEqual(settings.dictionaryEntries.first?.source, .autoLearn)
        learned.forEach { WordFix.forget($0, in: settings) }
        XCTAssertTrue(settings.dictionaryEntries.isEmpty)
    }

    @MainActor
    func testUndoLeavesAWordThatWasThereBefore() throws {
        let settings = try makeSettings()
        _ = settings.addDictionaryEntry(word: "Grafana", correction: nil)
        let learned = WordFix.learn(from: "call grafannah tomorrow", to: "call Grafana tomorrow", in: settings)
        XCTAssertEqual(settings.dictionaryEntries.map(\.correction), ["grafannah"])
        learned.forEach { WordFix.forget($0, in: settings) }
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["Grafana"])
        XCTAssertEqual(settings.dictionaryEntries.map(\.correction), [nil])
    }

    @MainActor
    func testAKnownWordIsNotAddedTwice() throws {
        let settings = try makeSettings()
        _ = settings.addDictionaryEntry(word: "React", correction: nil)
        XCTAssertTrue(WordFix.learn(from: "เขียนด้วย react นะ", to: "เขียนด้วย React นะ", in: settings).isEmpty)
        XCTAssertEqual(settings.dictionaryEntries.count, 1)
    }

    /// Home's whole path: open the editor, save, see what was learned, undo.
    @MainActor
    func testFixingARecentText() throws {
        let settings = try makeSettings()
        let state = AppState()
        state.recordTranscript("ประชุมกับทีมกราฟาน่าพรุ่งนี้", details: .init(raw: "raw", engineID: "x", cleanup: true))
        let entry = try XCTUnwrap(state.transcripts.entries.first)
        let fixing = FixingModel()
        fixing.begin(entry)
        XCTAssertEqual(fixing.editing, entry.id)
        fixing.draft = "ประชุมกับทีม Grafana พรุ่งนี้\n"
        fixing.save(entry, appState: state, settings: settings)
        XCTAssertNil(fixing.editing)
        let fixed = try XCTUnwrap(state.transcripts.entries.first)
        XCTAssertEqual(fixed.text, "ประชุมกับทีม Grafana พรุ่งนี้")
        XCTAssertEqual([fixed.id, fixed.date] as [AnyHashable], [entry.id, entry.date] as [AnyHashable])
        XCTAssertEqual(fixed.details?.raw, "raw", "a report still tells what OLIV heard")
        XCTAssertEqual(FixingModel.text(for: fixing.lessons[entry.id] ?? []), "Got it! OLIV will remember “Grafana”.")
        fixing.undo(fixed, settings: settings)
        XCTAssertTrue(settings.dictionaryEntries.isEmpty)
        XCTAssertNil(fixing.lessons[entry.id])

        // Saved without a change, or emptied: nothing happens.
        fixing.begin(fixed)
        fixing.draft = "  "
        fixing.save(fixed, appState: state, settings: settings)
        XCTAssertEqual(state.transcripts.entries.first?.text, fixed.text)
        XCTAssertTrue(fixing.lessons.isEmpty)
        // Repaired with ordinary words: said plainly.
        XCTAssertEqual(FixingModel.text(for: []), "Fixed. No new word to remember this time.")
    }
}

private extension WordFix.Lesson {
    var word: String {
        switch self {
        case .pair(_, let word), .word(let word): return word
        }
    }
}
