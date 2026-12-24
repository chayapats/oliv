import Foundation

/// After listening, the polisher's answer differs from the draft here and
/// there. For each difference the model is asked how likely its answer is
/// against the same answer with the draft's words put back. Where it is not
/// clearly surer of its own words, the draft's stay.
enum SecondThoughts {
    /// The draft's tokens and the answer's tokens that stand in their place.
    struct Change: Equatable { var draft: Range<Int>, answer: Range<Int> }

    /// More differences than this is a rewritten text; the guards judge that.
    static let most = 12

    /// Leaving these out is what the polisher is for.
    static let fillers: Set<String> = ["แบบว่า", "แบบ", "คือแบบ", "ก็คือแบบ", "เอ่อ", "เอิ่ม", "อืม", "อื๋ม", "เอ้ย", "เออ", "อ่า", "um", "uh"]

    /// Where two token lists differ, by the longest stretches they share.
    static func changes(_ draft: [Int], _ answer: [Int]) -> [Change] {
        var places = [Int: [Int]]()
        for (i, token) in answer.enumerated() { places[token, default: []].append(i) }
        var found = [Change]()
        func walk(_ d: Range<Int>, _ a: Range<Int>) {
            if d.isEmpty && a.isEmpty { return }
            var best = (d: d.lowerBound, a: a.lowerBound, count: 0), runs = [Int: Int]()
            for i in d {
                var next = [Int: Int]()
                for j in places[draft[i]] ?? [] where a.contains(j) {
                    let count = (runs[j - 1] ?? 0) + 1
                    next[j] = count
                    if count > best.count { best = (i - count + 1, j - count + 1, count) }
                }
                runs = next
            }
            guard best.count > 0 else { found.append(Change(draft: d, answer: a)); return }
            walk(d.lowerBound..<best.d, a.lowerBound..<best.a)
            walk(best.d + best.count..<d.upperBound, best.a + best.count..<a.upperBound)
        }
        walk(0..<draft.count, 0..<answer.count)
        // Two changes with one shared token between them are one change.
        return found.reduce(into: []) { all, change in
            if let last = all.last, change.draft.lowerBound - last.draft.upperBound == 1,
               change.answer.lowerBound - last.answer.upperBound == 1 {
                all[all.count - 1] = Change(draft: last.draft.lowerBound..<change.draft.upperBound,
                                            answer: last.answer.lowerBound..<change.answer.upperBound)
            } else { all.append(change) }
        }
    }

    /// Letters and digits only: spacing, punctuation and capitals are the model's to choose.
    static func bare(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || CharacterSet.nonBaseCharacters.contains($0)
        }))
    }

    /// Changes nobody needs to think about: none in the letters, a dropped
    /// filler, and มาก มาก written as มาก ๆ.
    static func wanted(from draft: String, to answer: String) -> Bool {
        let was = bare(draft), now = bare(answer)
        return was == now || now == "ๆ" || (now.isEmpty && fillers.contains(was))
    }
}
