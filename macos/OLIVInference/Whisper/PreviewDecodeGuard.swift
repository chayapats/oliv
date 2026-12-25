// How long an encode is, and when a decode stops. No MLX here, so the app's
// tests compile this file too.
import Foundation

enum PreviewDecodeGuard {
    static let sampleRate = 16_000
    static let hopLength = 160
    /// Whisper's window: 30 s, 3000 mel frames.
    static let windowFrames = 3_000

    /// Encoder input frames for `content` frames of audio: max(audio + tail,
    /// floor), rounded up to a whole half second (the conv stem halves it;
    /// whole steps keep the number of distinct shapes small), at most the
    /// 30 s window.
    static func encoderFrames(content: Int, floorSeconds: Double, tailSeconds: Double) -> Int {
        let perSecond = Double(sampleRate / hopLength)
        let wanted = max(Double(content) + tailSeconds * perSecond, floorSeconds * perSecond)
        let step = sampleRate / hopLength / 2
        return min(windowFrames, max(step, Int((wanted / Double(step)).rounded(.up)) * step))
    }

    /// A short window can make Whisper say the sentence again (and again): a
    /// run of this many text tokens seen earlier in the same decode ends it.
    static let repeatSpan = 10
    /// The same for a dictation's text, which a repeat sends to the full window:
    /// people do say ten tokens twice, fifteen hardly ever.
    static let finalRepeatSpan = 15
    /// The most frames of a dictation that are read in a short window, 15 s.
    /// Longer ones gain little from it and are read twice more often, which
    /// takes longer than the full window alone.
    static let longestShortRead = 1_500
    /// Tokens allowed per second of audio, plus a fixed allowance: well above
    /// what Thai and English speech needs, so only a runaway decode hits it.
    static let tokensPerSecond = 25.0
    static let tokenAllowance = 24

    static func tokenLimit(audioFrames: Int) -> Int {
        let seconds = Double(audioFrames * hopLength) / Double(sampleRate)
        return tokenAllowance + Int((seconds * tokensPerSecond).rounded(.up))
    }

    /// Where the decode started saying again what it already said: the index
    /// in `tokens` where the last `span` text tokens (timestamps skipped)
    /// begin, when that run appeared earlier too. nil when there is no repeat.
    static func repeatStart(_ tokens: [Int], timestampBegin: Int, span: Int = repeatSpan) -> Int? {
        guard span > 0, let last = tokens.last, last < timestampBegin else { return nil }
        var text: [Int] = [], positions: [Int] = []
        for (index, token) in tokens.enumerated() where token < timestampBegin {
            text.append(token); positions.append(index)
        }
        guard text.count >= 2 * span else { return nil }
        let tail = text[(text.count - span)...]
        for start in 0...(text.count - 2 * span) where text[start..<(start + span)].elementsEqual(tail) {
            return positions[text.count - span]
        }
        return nil
    }
}

/// Decoder context budget shared by full transcription and live previews.
/// Whisper's BPE tokenizer needs about a token per Thai letter, much more than
/// for English, so half a minute of steady Thai speech often takes more than half
/// of the decoder's positions. Keeping the previous-chunk prompt compact lets
/// both chunk 1 and subsequent chunks use the full remaining context window.
enum WhisperDecodeBudget {
    /// Trailing tokens kept from previous chunks as `<|startofprev|>` context.
    /// That is a phrase of Thai: enough to go on in the same way, and it leaves
    /// most positions to the window itself.
    static let maxPreviousPromptTokens = 64
    /// Leading tokens kept from an explicit/vocabulary `initialPrompt` on the
    /// first chunk so starred vocabulary terms at the head stay intact and most
    /// positions are left for the text.
    static let maxInitialPromptTokens = 96

    /// Select the conditioning prompt tokens to place after `<|startofprev|>`.
    static func promptTokens(
        from prompt: ArraySlice<Int>,
        maxTargetPositions: Int,
        basePrefixCount: Int,
        isInitialChunk: Bool
    ) -> ArraySlice<Int> {
        // Reserve 1 slot for `<|startofprev|>` and at least 1 slot to decode.
        let hardMax = max(0, maxTargetPositions - basePrefixCount - 2)
        let cap = min(hardMax, isInitialChunk ? maxInitialPromptTokens : maxPreviousPromptTokens)
        guard cap > 0, !prompt.isEmpty else { return prompt.prefix(0) }
        return isInitialChunk ? prompt.prefix(cap) : prompt.suffix(cap)
    }

    /// Maximum tokens a single 30 s decode may emit without exceeding the
    /// decoder's positional embedding table (`0..<maxTargetPositions`).
    static func tokenLimit(maxTargetPositions: Int, prefixCount: Int, previewLimit: Int? = nil) -> Int {
        let remaining = max(1, maxTargetPositions - prefixCount)
        if let previewLimit {
            return min(remaining, max(1, previewLimit))
        }
        return remaining
    }

    /// The model ends its text at the last decoder position whatever is still
    /// unsaid: every sequence it was trained on fits. An answer that long has
    /// run out of positions, not of speech, and the rest of its window was
    /// never written.
    static func ranOut(maxTargetPositions: Int, prefixCount: Int, tokens: Int) -> Bool {
        prefixCount + tokens + 1 >= maxTargetPositions
    }

    /// A window that ran out of positions with no timestamp to resume from is
    /// decoded again over two thirds of the audio, and the windows after it
    /// stay that short: the speaker is that fast. Never under 5 s.
    static let shortestSpan = 500
    static func shorterSpan(_ frames: Int) -> Int { max(shortestSpan, frames * 2 / 3) }

    /// The last window of a recording is at least this long, 5 s: the window
    /// before it ends early instead. Left on its own after a full window, a very
    /// short tail is often decoded again, or answered with words nobody said.
    static let shortestTail = 500

    /// The most frames the next window may take, `left` frames from the end
    /// of the recording, when windows take `span`.
    static func mostFrames(left: Int, span: Int) -> Int {
        guard left > span else { return left }
        return min(span, max(left - shortestTail, left / 2))
    }

    /// Where a window shorter than 30 s stops, so that it stops in a pause and
    /// not in a word: the middle of the quietest fifth of a second among
    /// `levels`, one loudness per frame of the window's last quarter.
    static func quietest(_ levels: [Float], run: Int = 20) -> Int {
        guard run > 0, levels.count > run else { return levels.count }
        var sum = levels[0..<run].reduce(0, +)
        var least = sum, start = 0
        for end in run..<levels.count {
            sum += levels[end] - levels[end - run]
            if sum < least { (least, start) = (sum, end - run + 1) }
        }
        return start + run / 2
    }
}

/// Whisper decodes a window again, at a higher temperature, when its text
/// looks like a repetition loop: the text is more than 2.4 times its DEFLATE
/// size. The reference measures UTF-8 bytes, a rule tuned on English, where a
/// letter is one byte. A Thai letter is three bytes and two of them hardly
/// change, so correct Thai crosses 2.4 by its length alone from about 240
/// characters (about 20 s of continuous speech): every such window was decoded
/// six times and the last, sampled at temperature 1, was kept.
///
/// Here a character costs one byte in any script, so 2.4 means in Thai what
/// it means in English. ASCII text gives exactly the reference's number.
enum WhisperRepetition {
    static let threshold = 2.4

    /// Whether an answer is a loop of the decoder. Somebody may also say one
    /// thing over and over: decoding that again gives it again, five times. The
    /// first answer, which takes the likeliest word every time, never leaves a
    /// loop before the decoder is full. The later ones, which draw lots, may.
    static func isLoop(ratio: Double, temperature: Float, reachedLimit: Bool) -> Bool {
        ratio > threshold && (reachedLimit || temperature > 0)
    }

    /// ASCII as it is; each other character one byte, numbered in the order
    /// it first appears. A text with more than 128 different non-ASCII
    /// characters keeps its UTF-8 bytes, as before.
    static func bytes(_ text: String) -> [UInt8] {
        var codes = [Unicode.Scalar: UInt8]()
        var bytes = [UInt8]()
        bytes.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                bytes.append(UInt8(scalar.value))
            } else if let code = codes[scalar] {
                bytes.append(code)
            } else if codes.count < 128 {
                let code = UInt8(128 + codes.count)
                codes[scalar] = code
                bytes.append(code)
            } else {
                return Array(text.utf8)
            }
        }
        return bytes
    }

    static func compressionRatio(_ text: String) throws -> Double {
        let bytes = bytes(text)
        let compressed = try (Data(bytes) as NSData).compressed(using: .zlib)
        return Double(bytes.count) / Double(max(1, compressed.length))
    }
}
