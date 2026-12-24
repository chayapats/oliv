/// The answer is the draft with a few words changed, so the draft says what the
/// model will most likely write next. It reads the draft's next words at once
/// and keeps those it would have written itself: the answer is the one it writes
/// a word at a time.
///
/// What a read costs goes by MLX's kernels for quantized weights. Up to a dozen
/// words each read all the weights for themselves; from there on they share them,
/// 32 at a time. So reads are full or very short.
enum GuessedWriting {
    /// Words guessed beside the one just written, while the answer follows the
    /// draft and while it is not clear where in the draft it goes on.
    static let ahead = 31, unsure = 2
    /// How much further on in the draft its next word is looked for.
    static let reach = 12

    /// Where in the draft the answer goes on.
    struct Place {
        let draft: [Int]
        private(set) var next = 0, sure = true
        /// Where the answer left the draft.
        private var left = 0

        init(_ draft: [Int]) { self.draft = draft }

        var guess: ArraySlice<Int> { draft[next..<min(next + (sure ? GuessedWriting.ahead : GuessedWriting.unsure), draft.count)] }

        /// The model wrote the first `agreed` words of the guess, then `word`.
        mutating func wrote(_ agreed: Int, then word: Int) {
            next += agreed
            if next < draft.count, draft[next] == word { (next, sure) = (next + 1, true); return }
            if sure || agreed > 0 { left = next }
            sure = false
            // A word from further on: what is between was left out. Any other
            // word stands for one of the draft's.
            let near = draft[left..<min(max(left, next) + GuessedWriting.reach, draft.count)]
            next = min((near.firstIndex(of: word) ?? next) + 1, draft.count)
        }
    }
}
