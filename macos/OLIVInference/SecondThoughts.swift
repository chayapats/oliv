import Foundation
import MLX
import MLXLLM
import MLXLMCommon

extension SecondThoughts {
    /// The answer, with the draft's words back wherever the model is not surer
    /// of its own by `margin` (in nats). `cache` holds the prompt, all but its
    /// last token `last`, up to `start`, and the answer after it.
    static func settle(_ written: GuessedWriting.Written, draft drafted: [Int], margin: Float, after last: Int, from start: Int,
                       cache: [RewindableCache], model: Gemma4Model, tokenizer: any Tokenizer) -> [Int] {
        let answer = written.tokens
        let text = { (ids: [Int]) in tokenizer.decode(tokenIds: ids, skipSpecialTokens: true) }
        let doubtful = changes(drafted, answer).filter {
            !wanted(from: text(Array(drafted[$0.draft])), to: text(Array(answer[$0.answer])))
        }
        guard !doubtful.isEmpty, doubtful.count <= most else { return answer }
        var settled = answer, held = answer.count
        // From the last to the first: up to a change the cache holds the answer
        // still, and only what follows is read again.
        for change in doubtful.reversed() {
            let back = text(Array(answer[..<change.answer.lowerBound] + drafted[change.draft] + answer[change.answer.upperBound...]))
            let other = tokenizer.encode(text: back.trimmingCharacters(in: .whitespacesAndNewlines), addSpecialTokens: false) + [written.end]
            held = zip(other, answer).prefix(held).prefix { $0 == $1 }.count
            cache.forEach { $0.trim($0.offset - start - held) }
            let read = [held == 0 ? last : answer[held - 1]] + other[held..<(other.count - 1)]
            let scores = model(MLXArray(read).expandedDimensions(axis: 0), cache: cache)[0].asType(.float32)
            let chosen = takeAlong(scores, MLXArray(Array(other[held...])).expandedDimensions(axis: 1), axis: 1).squeezed(axis: 1)
            let gain = written.likely[held...answer.count].reduce(0, +) - (chosen - logSumExp(scores, axis: 1)).sum().item(Float.self)
            if gain < margin { settled.replaceSubrange(change.answer, with: drafted[change.draft]) }
        }
        return settled
    }
}
