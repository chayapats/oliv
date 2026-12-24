// Gemma 4's audio encoder (E2B and E4B), after mlx-vlm's models/gemma4 (MIT).
// mlx-swift-lm reads only the text weights of these models. With this the
// cleanup model hears the recording beside the draft transcript.
import Foundation
import MLX
import MLXNN
@_spi(GemmaEncoder) import MLXLLM

/// 16 kHz mono samples to log-mel frames: 128 bands, a frame every 10 ms.
enum GemmaMel {
    static let bands = 128, frame = 320, hop = 160, fft = 512, floor: Float = 1e-3

    private static let window = MLXArray((0..<frame).map {
        Float(0.5 - 0.5 * Foundation.cos(2 * Double.pi * Double($0) / Double(frame)))
    })

    /// HTK triangles over the 257 bins, 0 to 8 kHz, not normalised.
    private static let filters: MLXArray = {
        let bins = fft / 2 + 1
        let top = 2595 * log10(1 + 8000.0 / 700)
        let edges = (0..<(bands + 2)).map { 700 * (pow(10, top * Double($0) / Double(bands + 1) / 2595) - 1) }
        var values = [Float](repeating: 0, count: bins * bands)
        for bin in 0..<bins {
            let hz = Double(bin) * 8000 / Double(bins - 1)
            for band in 0..<bands {
                let rising = (hz - edges[band]) / (edges[band + 1] - edges[band])
                let falling = (edges[band + 2] - hz) / (edges[band + 2] - edges[band + 1])
                values[bin * bands + band] = Float(max(0, min(rising, falling)))
            }
        }
        return MLXArray(values, [bins, bands])
    }()

    /// `[frames, 128]`.
    static func callAsFunction(_ samples: [Float]) -> MLXArray? {
        // Half a frame of silence first, so that frame 0 is centred on the start.
        let audio = [Float](repeating: 0, count: frame / 2) + samples
        // One sample more than the window is taken per frame, as in training.
        let frames = audio.count > frame ? (audio.count - frame - 1) / hop + 1 : 0
        guard frames > 0 else { return nil }
        let view = asStrided(MLXArray(audio), [frames, frame], strides: [hop, 1], offset: 0)
        return log(matmul(abs(rfft(view * window, n: fft, axis: -1)), filters) + floor)
    }
}

/// The encoder: two strided convolutions (a token every 40 ms), Conformer
/// blocks whose attention reaches 12 tokens back, and the projection into the
/// text model's embedding space.
final class GemmaAudio {
    private let weights: [String: MLXArray]
    private let layers: Int
    private let dtype: DType
    private static let chunk = 12, past = 12, heads = 8, cap: Float = 50
    /// The linear layers of the blocks are kept in 8 bits, half their size.
    private static let bits = 8, group = 64

    /// `file`: the `audio_tower.*` and `embed_audio.*` weights of the model.
    init(file: URL) throws {
        var weights = try loadArrays(url: file)
        layers = (0..<64).prefix { weights["audio_tower.layers.\($0).norm_out.weight"] != nil }.count
        guard layers > 0, let projection = weights["embed_audio.embedding_projection.weight"] else { throw RuntimeError.invalidModel }
        dtype = projection.dtype
        // One at a time, so that the full weights are never in memory together.
        for name in Array(weights.keys) where name.hasSuffix(".linear.weight") || name.hasSuffix(".relative_k_proj.weight") {
            // The scales in float16: in bfloat16 the output moves much further
            // from that of the full weights.
            let (packed, scales, biases) = quantized(weights[name]!.asType(.float16), groupSize: Self.group, bits: Self.bits)
            eval([packed, scales] + [biases].compactMap { $0 })
            weights[name] = packed
            weights[name + ".scales"] = scales
            weights[name + ".biases"] = biases
        }
        eval(Array(weights.values))
        self.weights = weights
    }

    private func w(_ name: String) -> MLXArray {
        guard let value = weights[name] else { preconditionFailure("audio weight \(name)") }
        return value
    }

    private func product(_ x: MLXArray, _ name: String) -> MLXArray {
        guard let scales = weights[name + ".scales"] else { return matmul(x, w(name).T) }
        return quantizedMM(x.asType(.float16), w(name), scales: scales, biases: weights[name + ".biases"], groupSize: Self.group, bits: Self.bits).asType(dtype)
    }

    private func norm(_ x: MLXArray, _ name: String) -> MLXArray {
        MLXFast.rmsNorm(x, weight: w(name + ".weight"), eps: 1e-6)
    }

    /// A linear layer that limits what goes in and what comes out.
    private func clipped(_ x: MLXArray, _ name: String) -> MLXArray {
        let y = product(clip(x, min: w(name + ".input_min"), max: w(name + ".input_max")), name + ".linear.weight")
        return clip(y, min: w(name + ".output_min"), max: w(name + ".output_max"))
    }

    private func feedForward(_ x: MLXArray, _ name: String) -> MLXArray {
        let y = silu(clipped(norm(x, name + ".pre_layer_norm"), name + ".ffw_layer_1"))
        return x + norm(clipped(y, name + ".ffw_layer_2"), name + ".post_layer_norm") * 0.5
    }

    private func convolution(_ x: MLXArray, _ name: String) -> MLXArray {
        let halves = split(clipped(norm(x, name + ".pre_layer_norm"), name + ".linear_start"), parts: 2, axis: -1)
        var y = halves[0] * sigmoid(halves[1])
        let kernel = w(name + ".depthwise_conv1d.weight")
        y = padded(y, widths: [0, .init((kernel.dim(1) - 1, 0)), 0])
        y = conv1d(y, kernel, groups: y.dim(-1))
        return clipped(silu(norm(y, name + ".conv_norm")), name + ".linear_end") + x
    }

    /// Sines and cosines of the distances 12…0.
    private func positions(_ width: Int) -> MLXArray {
        let half = width / 2
        let step = Foundation.log(10_000.0) / Double(half - 1)
        var values = [Float]()
        for distance in stride(from: Self.past, through: 0, by: -1) {
            let angles = (0..<half).map { Double(distance) * Foundation.exp(-step * Double($0)) }
            values += angles.map { Float(Foundation.sin($0)) } + angles.map { Float(Foundation.cos($0)) }
        }
        return MLXArray(values, [Self.past + 1, width])
    }

    /// `x`: `[1, time, width]`. Each block of 12 tokens attends to itself and to
    /// the 11 tokens before each of its own.
    private func attention(_ x: MLXArray, _ name: String, _ sines: MLXArray, _ mask: MLXArray) -> MLXArray {
        let time = x.dim(1), heads = Self.heads, size = x.dim(2) / heads, chunk = Self.chunk, context = chunk + Self.past
        let blocks = (time + chunk - 1) / chunk
        func project(_ part: String) -> MLXArray {
            clipped(x, name + "." + part).asType(.float32).reshaped([time, heads, size])
        }
        let ln2 = Foundation.log(2.0)
        let scale = softplus(w(name + ".per_dim_scale").asType(.float32)) * Float(1 / (Double(size).squareRoot() * ln2))
        let queries = padded(project("q_proj") * scale, widths: [.init((0, blocks * chunk - time)), 0, 0])
            .reshaped([blocks, chunk, heads, size]).transposed(2, 0, 1, 3)
        let reach = MLXArray.arange(blocks).expandedDimensions(axis: 1) * chunk + MLXArray.arange(context)
        func spread(_ y: MLXArray) -> MLXArray {
            padded(y, widths: [.init((Self.past, blocks * chunk - time)), 0, 0])[reach].transposed(2, 0, 1, 3)
        }
        let keys = spread(project("k_proj") * Float(Foundation.log(1 + M_E) / ln2)), values = spread(project("v_proj"))
        let relative = product(sines.asType(dtype), name + ".relative_k_proj.weight").asType(.float32)
            .reshaped([Self.past + 1, heads, size]).transposed(1, 2, 0)
        // [heads, blocks, 12, 13] for the distances, shifted to one row of the
        // 24 places per query.
        var distance = matmul(queries.reshaped([heads, blocks * chunk, size]), relative).reshaped([heads, blocks, chunk, Self.past + 1])
        distance = padded(distance, widths: [0, 0, 0, .init((0, context - Self.past))])
            .reshaped([heads, blocks, chunk * (context + 1)])[0..., 0..., ..<(chunk * context)]
            .reshaped([heads, blocks, chunk, context])
        var scores = matmul(queries, keys.transposed(0, 1, 3, 2)) + distance
        scores = which(mask, tanh(scores / Self.cap) * Self.cap, MLXArray(Float(-1e9)))
        let heard = matmul(softmax(scores, axis: -1), values).transposed(1, 2, 0, 3)
            .reshaped([1, blocks * chunk, heads * size])[0..., ..<time]
        return clipped(heard, name + ".post")
    }

    /// Which of the 24 places each query of each block may look at: itself and
    /// 11 before it, inside the recording.
    private func reachable(_ time: Int) -> MLXArray {
        let chunk = Self.chunk, past = Self.past, context = chunk + past, blocks = (time + chunk - 1) / chunk
        var allowed = [Bool]()
        for block in 0..<blocks {
            for query in 0..<chunk {
                for place in 0..<context {
                    let at = block * chunk + place - past, back = query + past - place
                    allowed.append(at >= 0 && at < time && back >= 0 && back < past)
                }
            }
        }
        return MLXArray(allowed, [blocks, chunk, context])
    }

    /// Embeddings for the text model, `[1, tokens, width]`: 25 a second.
    func encode(_ samples: [Float]) -> MLXArray? {
        guard let mel = GemmaMel.callAsFunction(samples) else { return nil }
        var x = mel.asType(dtype).reshaped([1, mel.dim(0), mel.dim(1), 1])
        for i in 0..<2 {
            let name = "audio_tower.subsample_conv_projection.layer\(i)"
            x = conv2d(padded(x, widths: [0, 1, 1, 0]), w(name + ".conv.weight"), stride: 2)
            x = relu(MLXFast.layerNorm(x, weight: w(name + ".norm.weight"), eps: 1e-6))
        }
        x = matmul(x.reshaped([1, x.dim(1), -1]), w("audio_tower.subsample_conv_projection.input_proj_linear.weight").T)
        let sines = positions(x.dim(-1)), mask = reachable(x.dim(1))
        for i in 0..<layers {
            let name = "audio_tower.layers.\(i)"
            x = feedForward(x, name + ".feed_forward1")
            x = x + norm(attention(norm(x, name + ".norm_pre_attn"), name + ".self_attn", sines, mask).asType(dtype), name + ".norm_post_attn")
            x = convolution(x, name + ".lconv1d")
            x = norm(feedForward(x, name + ".feed_forward2"), name + ".norm_out")
        }
        x = matmul(x, w("audio_tower.output_proj.weight").T) + w("audio_tower.output_proj.bias")
        x = MLXFast.rmsNorm(x, weight: MLXArray.ones([x.dim(-1)], dtype: dtype), eps: 1e-6)
        return matmul(x, w("embed_audio.embedding_projection.weight").T)
    }
}

/// The text model's token embeddings, with the recording in the place kept for
/// it while the prompt is read.
final class HearingEmbedding: QuantizedEmbedding {
    /// Not a parameter of the model, so not an `MLXArray` property.
    final class Heard { var audio: MLXArray?; var at = 0 }
    let heard = Heard()

    convenience init(_ other: QuantizedEmbedding) {
        self.init(weight: other.weight, scales: other.scales, biases: other.biases,
                  groupSize: other.groupSize, bits: other.bits, mode: other.mode)
        freeze()
    }

    override func callAsFunction(_ x: MLXArray) -> MLXArray {
        let words = super.callAsFunction(x)
        guard let audio = heard.audio else { return words }
        let after = heard.at + audio.dim(1)
        return concatenated([words[0..., ..<heard.at], audio.asType(words.dtype), words[0..., after...]], axis: 1)
    }
}

/// Lets a loaded Gemma 4 text model hear.
enum GemmaHearing {
    static let audioStart = 256_000, audioEnd = 258_883, turnEnd = 106
    /// `<eos>`, `<turn|>` and the tool call the model must not make.
    static let ends: Set<Int> = [1, 106, 50]
    /// Token 0 stands where the audio goes: its per-layer input is the one the
    /// model was trained to see beside audio.
    static let blank = 0

    static func embedding(of model: Gemma4Model) throws -> HearingEmbedding {
        let inner = model.languageModel.model
        if let ready = inner.embedTokens as? HearingEmbedding { return ready }
        guard let plain = inner.embedTokens as? QuantizedEmbedding else { throw RuntimeError.invalidModel }
        let hearing = HearingEmbedding(plain)
        try inner.update(modules: ModuleChildren.unflattened([("embed_tokens", hearing)]), verify: .none)
        return hearing
    }

    /// The model multiplies every embedding by this, the audio's too.
    static func scale(of model: Gemma4Model) -> Float { model.languageModel.model.embedScale }

    /// The prompt's tokens with room for `count` audio tokens at the end of the
    /// user's turn, and where they start.
    static func place(_ count: Int, in prompt: [Int]) throws -> (tokens: [Int], at: Int) {
        guard let end = prompt.lastIndex(of: turnEnd) else { throw RuntimeError.invalidModel }
        let audio = [audioStart] + [Int](repeating: blank, count: count) + [audioEnd]
        return (Array(prompt[..<end]) + audio + Array(prompt[end...]), end + 1)
    }
}
