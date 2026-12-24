// Loads Gemma 4 without its largest table in memory. mlx-swift-lm's loader
// reads every tensor; the per-layer embeddings, half of E2B, are only looked up.
import Foundation
import MLX
@_spi(GemmaEncoder) import MLXLLM
import MLXLMCommon
import MLXNN

/// An embedding table that stays in its file: the rows of the words in the
/// text are copied out by the CPU, and the GPU never sees the rest. The table
/// is held as bytes, because nothing aligns a tensor in a safetensors file.
final class FileEmbedding: QuantizedEmbedding {
    private var scale = DType.bfloat16

    convenience init?(_ other: QuantizedEmbedding, bytes: [String: MLXArray]) {
        guard let weight = bytes["weight"], let scales = bytes["scales"], other.biases == nil || bytes["biases"] != nil else { return nil }
        self.init(weight: weight, scales: scales, biases: bytes["biases"],
                  groupSize: other.groupSize, bits: other.bits, mode: other.mode)
        scale = other.scales.dtype
        freeze()
    }

    override func callAsFunction(_ x: MLXArray) -> MLXArray {
        let rows = x.flattened()
        func read(_ table: MLXArray, _ type: DType) -> MLXArray { table.take(rows, axis: 0, stream: .cpu).view(dtype: type) }
        return dequantized(read(weight, .uint32), scales: read(scales, scale), biases: biases.map { read($0, scale) },
                           groupSize: groupSize, bits: bits, mode: mode).reshaped(x.shape + [-1])
    }
}

enum GemmaLoader {
    static let table = "embed_tokens_per_layer"

    /// The model in `directory`, which must be a Gemma 4.
    static func container(from directory: URL) async throws -> ModelContainer {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        let config = try Data(contentsOf: directory.appendingPathComponent("config.json"))
        let base = try decoder.decode(BaseConfiguration.self, from: config)
        guard base.modelType == "gemma4" else { throw RuntimeError.invalidModel }
        let model = Gemma4Model(try decoder.decode(Gemma4Configuration.self, from: config))
        // Nothing is read yet: a tensor's bytes are, when it is evaluated.
        let weights = model.sanitize(weights: try WhisperWeights.load(directory: directory))
        quantize(model: model) { path, _ in
            weights[path + ".scales"] == nil ? nil : base.perLayerQuantization?.quantization(layer: path)?.asTuple
        }
        try model.update(parameters: ModuleParameters.unflattened(weights), verify: .all)
        let inner = model.languageModel.model
        if case .value(let plain as QuantizedEmbedding)? = inner.children()[table], let mapped = FileEmbedding(plain, bytes: try mapped(in: directory)) {
            try inner.update(modules: ModuleChildren.unflattened([(table, mapped)]), verify: .none)
        }
        eval(model)
        let tokenizer = GemmaTokenizer(rust: try RustTokenizer(directory: directory))
        return ModelContainer(context: ModelContext(configuration: ModelConfiguration(directory: directory, eosTokenIds: GemmaHearing.ends), model: model,
                                                    processor: ChatPrompt(tokenizer: tokenizer), tokenizer: tokenizer))
    }

    /// The table's tensors, each as rows of bytes over the mapped file: a page is
    /// read when it is first used, and the system can take it back.
    private static func mapped(in directory: URL) throws -> [String: MLXArray] {
        let page = Int(getpagesize())
        var found = [String: MLXArray]()
        for url in try WhisperWeights.safetensors(in: directory) {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let size = try file.read(upToCount: 8), size.count == 8 else { throw RuntimeError.invalidModel }
            let header = Int(size.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) })
            guard header < 1 << 28, let json = try file.read(upToCount: header),
                  let entries = try JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw RuntimeError.invalidModel }
            for (name, entry) in entries where name.contains(table + ".") {
                guard let entry = entry as? [String: Any], let rows = (entry["shape"] as? [Int])?.first,
                      let range = entry["data_offsets"] as? [Int], range.count == 2 else { throw RuntimeError.invalidModel }
                let start = 8 + header + range[0], end = 8 + header + range[1], lead = start % page, row = (end - start) / rows
                let pages = (lead + end - start + page - 1) / page
                // MLX counts in 32 bits. Only E4B's table in 8 bits is larger; it is loaded.
                guard pages * page <= Int32.max else { continue }
                guard try file.seekToEnd() >= end, let memory = mmap(nil, pages * page, PROT_READ, MAP_PRIVATE, file.fileDescriptor, off_t(start - lead)),
                      memory != MAP_FAILED else { throw RuntimeError.invalidModel }
                let bytes = MLXArray(rawPointer: memory, [pages, page], dtype: .uint8) { munmap(memory, pages * page) }
                found[String(name.split(separator: ".").last!)] = asStrided(bytes, [rows, row], strides: [row, 1], offset: lead, stream: .cpu)
            }
        }
        return found
    }
}

/// A user's message in the model's chat template.
private struct ChatPrompt: UserInputProcessor {
    let tokenizer: any MLXLMCommon.Tokenizer
    func prepare(input: UserInput) throws -> LMInput {
        LMInput(tokens: MLXArray(try tokenizer.applyChatTemplate(
            messages: DefaultMessageGenerator().generate(from: input), tools: input.tools, additionalContext: input.additionalContext)))
    }
}
