import Foundation
import MLX
import MLXLLM
import MLXLMCommon

/// The keys and values of one layer, of which the last can be taken back. The
/// library's cache for the layers that look back only so far is a ring: what it
/// has written over is gone.
final class RewindableCache: KVCache {
    private var keys: MLXArray?, values: MLXArray?
    /// How far back a word looks, itself included; nil for all the way.
    private let window: Int?
    /// The place in the text of the first row held.
    private var first = 0
    private(set) var offset = 0
    private static let step = 128

    init(window: Int?) { self.window = window }

    var maxSize: Int? { window }
    var isTrimmable: Bool { true }
    var state: [MLXArray] {
        get { innerState() }
        set { (keys, values, first, offset) = (newValue[0], newValue[1], 0, newValue[0].dim(2)) }
    }
    var metaState: [String] { get { [""] } set {} }
    func innerState() -> [MLXArray] { [keys, values].compactMap { $0 } }

    /// Where the answer starts, once the prompt is read: nothing before it is
    /// taken back.
    var floor: Int?

    func update(keys newKeys: MLXArray, values newValues: MLXArray) -> (MLXArray, MLXArray) {
        let count = newKeys.dim(2)
        var start = offset - first
        if (keys?.dim(2) ?? 0) < start + count {
            // What no word of the answer can see is left out.
            let past = floor.flatMap { floor in window.map { max(0, floor - ($0 - 1) - first) } } ?? 0
            func grown(_ held: MLXArray?, _ new: MLXArray) -> MLXArray {
                let room = MLXArray.zeros([new.dim(0), new.dim(1), floor == nil ? count : count + Self.step, new.dim(3)], dtype: new.dtype)
                guard let held, start > past else { return room }
                return concatenated([held[.ellipsis, past..<start, 0...], room], axis: 2)
            }
            (keys, values) = (grown(keys, newKeys), grown(values, newValues))
            first += past
            start -= past
        }
        let end = start + count
        keys![.ellipsis, start..<end, 0...] = newKeys
        values![.ellipsis, start..<end, 0...] = newValues
        offset += count
        let seen = window.map { max(0, start - ($0 - 1)) } ?? 0
        return (keys![.ellipsis, seen..<end, 0...], values![.ellipsis, seen..<end, 0...])
    }

    @discardableResult func trim(_ n: Int) -> Int {
        let back = min(n, offset - first)
        offset -= back
        return back
    }

    func makeMask(n: Int, windowSize: Int?, returnArray: Bool) -> MLXFast.ScaledDotProductAttentionMaskMode {
        if n == 1 { return .none }
        guard let window else { return .causal }
        let past = min(offset - first, window - 1)
        return past + n <= window ? .causal : .array(createCausalMask(n: n, offset: past, windowSize: window))
    }

    func copy() -> any KVCache { twin() }

    func twin() -> RewindableCache {
        let new = RewindableCache(window: window)
        (new.keys, new.values, new.first, new.offset, new.floor) = (keys.map { $0[.ellipsis] }, values.map { $0[.ellipsis] }, first, offset, floor)
        return new
    }
}

/// How the prompts begin: the instruction, and the words of the dictionary. Each
/// beginning is read once and kept, one for the text with its recording, one
/// for the text alone.
final class PromptOpenings {
    private var kept = [(tokens: ArraySlice<Int>, cache: [RewindableCache])]()

    /// Fewer words than this are read again every time.
    private static let worthwhile = 32, most = 3

    /// A cache with the beginning of `prompt` in it, up to where `other`, the
    /// same prompt around another text, goes on differently.
    func cache(for prompt: [Int], other: [Int], model: Gemma4Model, new: () throws -> [RewindableCache]) rethrows -> (cache: [RewindableCache], known: Int) {
        let shared = zip(prompt, other).prefix { $0 == $1 }.count
        guard shared >= Self.worthwhile else { return (try new(), 0) }
        if let ready = kept.first(where: { $0.tokens == prompt[..<shared] }) { return (ready.cache.map { $0.twin() }, shared) }
        let cache = try new()
        _ = model(MLXArray(Array(prompt[..<shared])).expandedDimensions(axis: 0), cache: cache)
        eval(cache)
        kept = kept.suffix(Self.most - 1) + [(prompt[..<shared], cache.map { $0.twin() })]
        return (cache, shared)
    }
}

extension GuessedWriting {
    struct Written {
        var tokens = [Int](), stopReason = "length"
        /// The token that ended the answer, and how likely each token and it were.
        var end = GemmaHearing.turnEnd, likely = [Float]()
    }

    /// `last`: the prompt's last token, still to be read. `scored`: whether the
    /// likelihoods are wanted. `late`: whether nobody waits for the answer any
    /// more; it then ends where it is.
    static func write(after last: Int, draft: [Int], maxTokens: Int, scored: Bool, cache: [RewindableCache], model: Gemma4Model, late: () -> Bool) -> Written {
        var out = Written(), place = Place(draft + [GemmaHearing.turnEnd]), token = last
        while true {
            if late() { out.stopReason = "late"; return out }
            let guess = place.guess
            let scores = model(MLXArray([token] + guess).expandedDimensions(axis: 0), cache: cache)[0]
            let best = scores.argMax(axis: -1)
            var likely: MLXArray?
            if scored {
                let exact = scores.asType(.float32)
                likely = exact.max(axis: -1) - logSumExp(exact, axis: -1)
            }
            eval([best] + [likely].compactMap { $0 })
            let own = best.asArray(Int.self), agreed = zip(own, guess).prefix { $0 == $1 }.count
            if let likely { out.likely += likely.asArray(Float.self)[...agreed] }
            for id in own[...agreed] {
                if GemmaHearing.ends.contains(id) { (out.stopReason, out.end) = ("stop", id); return out }
                out.tokens.append(id)
                if out.tokens.count == maxTokens { return out }
            }
            cache.forEach { $0.trim(guess.count - agreed) }
            token = own[agreed]
            place.wrote(agreed, then: token)
        }
    }
}
