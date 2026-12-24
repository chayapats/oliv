import Foundation
import MLXLMCommon

/// Gemma 4's tokenizer. Its chat template always comes out the same for what
/// this helper asks, one message of the user without thinking, so it is written
/// out here and no template engine is needed.
struct GemmaTokenizer: MLXLMCommon.Tokenizer {
    let rust: RustTokenizer
    let bosToken: String? = "<bos>", eosToken: String? = "<eos>", unknownToken: String? = "<unk>"
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { rust.encode(text, special: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { rust.decode(tokenIds, skipSpecial: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? {
        let ids = rust.encode(token, special: false)
        return ids.count == 1 ? ids[0] : nil
    }
    func convertIdToToken(_ id: Int) -> String? { rust.decode([id], skipSpecial: false) }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) throws -> [Int] {
        guard messages.count == 1, tools == nil, let content = messages[0]["content"] as? String else { throw RuntimeError.invalidRequest }
        return rust.encode("<bos><|turn>user\n" + content.trimmingCharacters(in: .whitespacesAndNewlines) + "<turn|>\n<|turn>model\n", special: false)
    }
}
