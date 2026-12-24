// "Fix a word" on Home: the user puts a recent text right, and OLIV works out
// which word to remember from the difference.
//
// Two parts, both pure so they are tested without a window:
//   • `changes` finds the words that were changed. Thai is written without
//     spaces and an unknown word pulls its neighbours along when it is split
//     into words ("ทีมกราฟาน่า" → ที·มกรา·ฟา·น่า), so the difference is cut
//     again at the word ends the other side shows.
//     How macOS splits Thai is not the same on every Mac, nor on one Mac from
//     day to day: "บางแก" came back whole and as บาง·แก. No rule here may need
//     one of the two.
//   • `lesson` decides what is safe to remember. A pair ("กราฟาน่า" → "Grafana")
//     is applied to every later dictation, so it is only learned when the two
//     sound alike, and never when the replaced word is an everyday word of the
//     same script ("form" → "from"): that would break other sentences.

import AppKit
import NaturalLanguage

enum WordFix {
    struct Change: Equatable {
        let heard: String
        let word: String
        /// A capital says nothing about a word that starts a sentence.
        var startsSentence = false
    }

    enum Lesson: Equatable {
        /// Type `word` whenever `heard` is recognised.
        case pair(heard: String, word: String)
        /// Listen for this spelling; nothing is ever replaced.
        case word(String)
    }

    /// Longer than this is a rewritten sentence, not a corrected word.
    static let maxLength = 40

    // MARK: What changed

    /// `split` cuts a text into words and what stands between them.
    static func changes(from old: String, to new: String, split: (String) -> [String] = tokens) -> [Change] {
        let a = split(old), b = split(new)
        let common = commonTokens(a, b)
        var out: [Change] = []
        var i = 0, j = 0
        for (nextA, nextB) in common + [(a.count, b.count)] {
            if nextA > i, nextB > j, var change = trimmed(Array(a[i..<nextA]), Array(b[j..<nextB])) {
                change.startsSentence = startsSentence(change.word, after: b[..<j].joined(), in: b[j..<nextB].joined())
                if !out.contains(change) { out.append(change) }
            }
            i = nextA + 1
            j = nextB + 1
        }
        return out
    }

    /// Words, and what stands between them, in order.
    static func tokens(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var out: [String] = []
        var end = text.startIndex
        for range in tokenizer.tokens(for: text.startIndex..<text.endIndex) {
            if range.lowerBound > end { out.append(String(text[end..<range.lowerBound])) }
            out.append(String(text[range]))
            end = range.upperBound
        }
        if end < text.endIndex { out.append(String(text[end...])) }
        return out
    }

    private static func startsSentence(_ word: String, after before: String, in stretch: String) -> Bool {
        let lead = before + (stretch.range(of: word).map { String(stretch[..<$0.lowerBound]) } ?? "")
        let last = lead.last { !$0.isWhitespace || $0.isNewline }
        return last.map { $0.isNewline || ".!?…".contains($0) } ?? true
    }

    /// Longest common subsequence, as index pairs.
    private static func commonTokens(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var length = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                length[i][j] = a[i] == b[j] ? length[i + 1][j + 1] + 1 : max(length[i + 1][j], length[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                pairs.append((i, j)); i += 1; j += 1
            } else if length[i + 1][j] >= length[i][j + 1] { i += 1 } else { j += 1 }
        }
        return pairs
    }

    /// One changed stretch without the words both sides still share at its ends.
    private static func trimmed(_ a: [String], _ b: [String]) -> Change? {
        var old = Array(a.joined()), new = Array(b.joined())
        var endsOld = ends(a), endsNew = ends(b)
        var shared = zip(old, new).prefix { $0 == $1 }.count
        while shared > 0, !canCut(old, new, shared, shared, endsOld, endsNew) { shared -= 1 }
        old.removeFirst(shared)
        new.removeFirst(shared)
        endsOld = Set(endsOld.map { $0 - shared })
        endsNew = Set(endsNew.map { $0 - shared })
        shared = zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count
        while shared > 0, !canCut(old, new, old.count - shared, new.count - shared, endsOld, endsNew) { shared -= 1 }
        old.removeLast(shared)
        new.removeLast(shared)
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        let heard = String(old).trimmingCharacters(in: edges)
        let word = String(new).trimmingCharacters(in: edges)
        guard !heard.isEmpty, !word.isEmpty, heard != word else { return nil }
        return Change(heard: heard, word: word)
    }

    /// Where each token ends, counted in characters.
    private static func ends(_ tokens: [String]) -> Set<Int> {
        var at = 0
        return Set(tokens.map { at += $0.count; return at }).union([0])
    }

    /// Both texts may be cut here.
    private static func canCut(_ old: [Character], _ new: [Character], _ i: Int, _ j: Int,
                               _ endsOld: Set<Int>, _ endsNew: Set<Int>) -> Bool {
        guard splits(old, i), splits(new, j) else { return false }
        if j > 0, j < new.count, isThai(new[j - 1]), isThai(new[j]) {
            // Nothing but the splitter says a word ends here, so both must: a
            // word one of them shows whole ("บางแค") is never cut.
            return endsOld.contains(i) && endsNew.contains(j)
        }
        // The corrected text shows it: a space, or another script.
        return endsOld.contains(i) || endsNew.contains(j)
    }

    private static let leadingVowels: Set<Character> = ["เ", "แ", "โ", "ใ", "ไ"]
    private static let followingMarks: Set<Unicode.Scalar> = ["ะ", "า", "ำ", "ๅ", "ๆ", "ฯ"]

    private static func splits(_ text: [Character], _ at: Int) -> Bool {
        guard at > 0, at < text.count else { return true }
        let before = text[at - 1], after = text[at]
        if isLatin(before), isLatin(after) { return false }
        if leadingVowels.contains(before) { return false }
        return !(after.unicodeScalars.first.map(followingMarks.contains) ?? false)
    }

    private static func isLatin(_ c: Character) -> Bool { !isThai(c) && (c.isLetter || c.isNumber) }
    private static func isThai(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0x0E00...0x0E7F).contains($0.value) }
    }

    // MARK: What to remember

    /// nil: the text is right now, and there is nothing worth remembering.
    static func lesson(for change: Change, everyday: (String) -> Bool = isEveryday) -> Lesson? {
        let heard = change.heard, word = change.word
        guard heard.count <= maxLength, word.count <= maxLength,
              heard.filter({ !$0.isWhitespace }) != word.filter({ !$0.isWhitespace }),
              // Also drops numbers, addresses and anything that looks like a secret.
              AutoLearn.makeCandidate(word: word, correction: heard, reason: AutoLearnCandidate.reasonAddWord) != nil
        else { return nil }
        // A capital inside a sentence makes a name of an ordinary word ("Slack").
        let capitals = word.filter(\.isUppercase).count
        let isName = capitals >= 2 || (capitals == 1 && word.count >= 4 && !change.startsSentence)
        if heard.lowercased() == word.lowercased() {
            // "react" → "React". Not "the" → "The", nor "Today" at a sentence start.
            return isName ? .word(word) : nil
        }
        let sameScript = heard.contains(where: isThai) == word.contains(where: isThai)
        if soundAlike(heard, word), !(sameScript && everyday(heard)) {
            return .pair(heard: heard, word: word)
        }
        return isName || !everyday(word) ? .word(word) : nil
    }

    /// Every part of it is in the Mac's own word lists.
    static func isEveryday(_ text: String) -> Bool {
        if text.contains(where: isThai) {
            // The Thai splitter works from a dictionary: a word it knows stays whole.
            return tokens(text).filter { $0.contains(where: \.isLetter) }.count == 1
        }
        let checker = NSSpellChecker.shared
        // A name the user taught the Mac to spell is no everyday word.
        if checker.hasLearnedWord(text) { return false }
        return checker.checkSpelling(of: text.lowercased(), startingAt: 0, language: "en", wrap: false,
                                     inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// Rough, and across scripts: the consonants, with the ones Thai and
    /// English speakers swap put in one class ("ฟอร์เวิร์ด" and "forward").
    static func soundAlike(_ a: String, _ b: String) -> Bool {
        let x = consonants(a), y = consonants(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return AutoLearn.levenshtein(x, y) * 2 <= max(x.count, y.count)
    }

    static func consonants(_ text: String) -> String {
        var latin = text
        if text.contains(where: isThai) {
            latin = text.applyingTransform(.toLatin, reverse: false) ?? text
            latin = latin.replacingOccurrences(of: "x", with: "")   // อ, a silent carrier
        }
        latin = (latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin).lowercased()
        for (from, to) in [("ch", "s"), ("sh", "s"), ("tion", "sn"), ("ph", "p"), ("ck", "k"), ("x", "ks"),
                           ("ce", "s"), ("ci", "s"), ("cy", "s")] {
            latin = latin.replacingOccurrences(of: from, with: to)
        }
        let classes: [Character: Character] = [
            "k": "K", "g": "K", "c": "K", "q": "K", "p": "P", "b": "P", "f": "P", "v": "W", "w": "W",
            "t": "T", "d": "T", "s": "S", "z": "S", "j": "S", "l": "L", "r": "L", "m": "M", "n": "N",
        ]
        var out = ""
        for c in latin.compactMap({ classes[$0] }) where out.last != c { out.append(c) }
        return out
    }

    // MARK: Remembering, and taking it back

    /// One word that went to My words, with what is needed to undo it.
    struct Learned: Equatable, Identifiable {
        let entry: DictionaryEntry
        /// The entry this one replaced (a word that gained what is misheard).
        let previous: DictionaryEntry?
        var id: String { entry.id }
    }

    /// Put `text` right in the dictionary's eyes: every lesson goes through the
    /// same add path as a word typed on the My words page.
    @MainActor
    static func learn(from old: String, to new: String, in settings: OLIVSettings) -> [Learned] {
        changes(from: old, to: new).compactMap { change in
            let word: String, heard: String?
            switch lesson(for: change) {
            case .pair(let h, let w): (word, heard) = (w, h)
            case .word(let w): (word, heard) = (w, nil)
            case nil: return nil
            }
            // A word alone adds nothing to one that is there in any form.
            let same = settings.dictionaryEntries.filter {
                DictionaryEntry.dedupeKey(for: $0.word) == DictionaryEntry.dedupeKey(for: word)
            }
            if heard == nil, !same.isEmpty { return nil }
            guard let entry = settings.addDictionaryEntry(word: word, correction: heard, source: .autoLearn) else { return nil }
            return Learned(entry: entry, previous: same.first { $0.id == entry.id })
        }
    }

    @MainActor
    static func forget(_ learned: Learned, in settings: OLIVSettings) {
        if let previous = learned.previous {
            settings.updateDictionaryEntry(id: previous.id, word: previous.word, correction: previous.correction)
        } else {
            settings.removeDictionaryEntry(learned.entry.id)
        }
    }
}
