import Foundation
@preconcurrency import AVFoundation
import MLX
import MLXLLM
import MLXLMCommon

// Only this helper links MLX. The UI and Rust ping do not initialise Metal.
enum RuntimeError: Error { case invalidRequest, invalidModel, missingModel, invalidLanguage, invalidAudio }

actor ModelRuntime {
    /// The one speech engine. The id is the slot, whatever weights are in it: it
    /// must match the Rust worker and the app's `X1Profile.turboID`.
    static let speechEngine = "oliv-typhoon-bi-v2"
    // The app downloads and checks the models. This helper only reads the
    // folders it is told, and never connects to anything.
    static let speechDirectory = ProcessInfo.processInfo.environment["OLIV_WHISPER_MODEL_DIRECTORY"]
    static let cleanupDirectory = ProcessInfo.processInfo.environment["OLIV_CLEANUP_MODEL_DIRECTORY"]
    /// The audio encoder of the cleanup model, in a file of its own: the
    /// text weights' folder holds no audio. Without it the model only reads.
    static let hearingFile = ProcessInfo.processInfo.environment["OLIV_HEARING_FILE"].map { URL(fileURLWithPath: $0) }
    /// The longest recording the encoder was trained on.
    static let longestHearing = 30 * 16_000
    private var hearing: GemmaAudio?
    private var openings = PromptOpenings()
    private var whisper: WhisperModel?
    private var cleanup: Task<ModelContainer, Error>?
    private var cleanupLoadEpoch: UInt64 = 0
    private var residency = CleanupResidency()
    private var cleanupIdleTask: Task<Void, Never>?
    private var cleanupWarmTask: Task<Void, Never>?
    private var memoryPressure: DispatchSourceMemoryPressure?
    // Evaluation may shorten the interval, or disable idle eviction with 0.
    // The shipping default keeps brief pauses warm and releases long idle RAM.
    private var cleanupIdleSeconds: Double = {
        guard let raw = ProcessInfo.processInfo.environment["OLIV_CLEANUP_IDLE_SECONDS"],
              let seconds = Double(raw), seconds.isFinite, seconds >= 0 else { return 30 }
        return min(seconds, 3600)
    }()

    private func monitorMemoryPressure() {
        guard memoryPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            Task { await self?.trimCleanup() }
        }
        memoryPressure = source
        source.resume()
    }

    private func beginCleanupUse() {
        cleanupIdleTask?.cancel()
        cleanupIdleTask = nil
        residency.begin()
    }

    private func endCleanupUse() {
        residency.end()
        scheduleCleanupEviction()
    }

    private func trimCleanup() {
        residency.requestEviction()
        scheduleCleanupEviction()
    }

    private func scheduleCleanupEviction() {
        guard residency.users == 0 else { return }
        cleanupIdleTask?.cancel()
        cleanupIdleTask = nil
        guard cleanup != nil else {
            if residency.evictionRequested { residency.didEvict() }
            return
        }
        guard residency.recordings.isEmpty || residency.evictionRequested else { return }
        guard residency.evictionRequested || cleanupIdleSeconds > 0 else { return }
        let epoch = residency.epoch
        let delay = residency.evictionRequested ? 0 : cleanupIdleSeconds
        cleanupIdleTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            // Run after the caller returns and releases its local model/stream.
            await self?.evictCleanup(epoch: epoch)
        }
    }

    private func evictCleanup(epoch: UInt64) {
        guard residency.canEvict(epoch: epoch) else { return }
        cleanup = nil
        hearing = nil
        openings = PromptOpenings()
        residency.didEvict()
        cleanupIdleTask = nil
        Memory.clearCache()
        limitWork()
    }

    private func prewarmCleanup() async throws {
        beginCleanupUse()
        defer { endCleanupUse() }
        _ = try await cleanupModel()
        warmHearing()
        Memory.clearCache()
    }

    /// The audio encoder loads with the model, not in the first dictation.
    private func warmHearing() {
        guard hearing == nil, cleanup != nil, let file = Self.hearingFile, let ears = try? GemmaAudio(file: file) else { return }
        if let heard = ears.encode([Float](repeating: 0, count: 16_000)) { eval(heard) }
        hearing = ears
        Memory.clearCache()
        limitWork()
    }

    private func loadWhisper(_ selected: String) async throws -> WhisperModel {
        guard selected == Self.speechEngine else { throw RuntimeError.invalidModel }
        if let whisper { return whisper }
        guard let path = Self.speechDirectory else { throw RuntimeError.missingModel }
        Memory.clearCache()
        let resources = ProcessInfo.processInfo.environment["OLIV_WHISPER_TOKENIZER"]
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("whisper-tokenizer").path
        let loaded = try await WhisperModel.fromDirectory(URL(fileURLWithPath: path, isDirectory: true),
                                                          tokenizerDirectory: URL(fileURLWithPath: resources))
        whisper = loaded
        limitWork()
        return loaded
    }

    /// What a request may use on top of the models. MLX otherwise queues work far
    /// ahead of the GPU, with the memory for all of it, most of all while the
    /// recogniser listens. At the limit it waits for work to finish instead.
    static let work = 256 << 20

    private func limitWork() { Memory.memoryLimit = Memory.activeMemory + Self.work }

    private func cleanupModel() async throws -> ModelContainer {
        if let cleanup { return try await cleanup.value }
        guard let path = Self.cleanupDirectory else { throw RuntimeError.missingModel }
        let task = Task { try await GemmaLoader.container(from: URL(fileURLWithPath: path, isDirectory: true)) }
        cleanupLoadEpoch &+= 1
        openings = PromptOpenings()
        let epoch = cleanupLoadEpoch
        cleanup = task
        do {
            let model = try await task.value
            limitWork()
            return model
        }
        catch {
            if cleanupLoadEpoch == epoch { cleanup = nil }
            throw error
        }
    }

    /// Cleanup replies are one sentence; voice-editing transforms (Command mode,
    /// translation) ask for more, up to this ceiling.
    static let maxGenerationTokens = 1024

    /// The answer and why generation stopped: "stop" when the model ended
    /// it, "length" when it was still writing at `maxTokens` (the text is cut
    /// off).
    private func generate(_ content: String, draft: (text: String, margin: Float?)? = nil, maxTokens: Int = 200, until: ContinuousClock.Instant? = nil) async throws -> (text: String, stopReason: String) {
        beginCleanupUse()
        defer { endCleanupUse() }
        return try await answer(content, draft: draft, maxTokens: maxTokens, until: until, from: cleanupModel())
    }

    /// Greedy. `samples`: a recording to hear too, at the end of the user's turn.
    /// `until`: how long somebody waits for the answer. Writing it any longer
    /// would only hold up the next dictation.
    private func answer(_ content: String, samples: [Float]? = nil, draft: (text: String, margin: Float?)? = nil, maxTokens: Int, until: ContinuousClock.Instant?, from container: ModelContainer) async throws -> (text: String, stopReason: String) {
        let late = { until.map { ContinuousClock.now >= $0 } ?? false }
        func tokens(_ content: String) async throws -> [Int] {
            try await container.prepare(input: UserInput(prompt: content, additionalContext: ["enable_thinking": false])).text.tokens.asArray(Int.self)
        }
        let spoken = try await tokens(content)
        let around = draft.map { content.replacingOccurrences(of: $0.text, with: "") }
        let other = if let around { try await tokens(around) } else { [Int]() }
        nonisolated(unsafe) let ears = hearing, openings = openings
        return try await container.perform { context in
            guard let model = context.model as? Gemma4Model else { throw RuntimeError.invalidModel }
            let embedding = try GemmaHearing.embedding(of: model).heard
            let opening = try openings.cache(for: spoken, other: other, model: model) {
                try model.newCache(parameters: nil).map { RewindableCache(window: $0.maxSize) }
            }
            let cache = opening.cache
            var prompt = spoken
            if let samples {
                guard let audio = ears?.encode(samples) else { throw RuntimeError.invalidAudio }
                let place = try GemmaHearing.place(audio.dim(1), in: spoken)
                let scaled = audio / GemmaHearing.scale(of: model)
                eval(scaled)
                prompt = place.tokens
                (embedding.audio, embedding.at) = (scaled, place.at - opening.known)
            }
            // Only the cache of the prompt is computed, not a score for every word
            // of the vocabulary at every place, nor the layers above the cache's.
            let start = prompt.count - 1, step = samples == nil ? 512 : prompt.count
            for from in stride(from: opening.known, to: start, by: step) {
                _ = model(MLXArray(Array(prompt[from..<min(from + step, start)])).expandedDimensions(axis: 0), cache: cache)
                eval(cache)
            }
            embedding.audio = nil
            cache.forEach { $0.floor = start }
            // Without a draft nothing is guessed, and it writes a word at a time.
            let drafted = draft.map { context.tokenizer.encode(text: $0.text, addSpecialTokens: false) } ?? []
            let answer = GuessedWriting.write(after: prompt[start], draft: drafted, maxTokens: maxTokens, scored: draft?.margin != nil, cache: cache, model: model, late: late)
            var written = answer.tokens
            if let margin = draft?.margin, answer.stopReason == "stop", !written.isEmpty {
                written = SecondThoughts.settle(answer, draft: drafted, margin: margin, after: prompt[start], from: start, cache: cache,
                                                model: model, tokenizer: context.tokenizer)
            }
            Memory.clearCache()
            return (context.tokenizer.decode(tokenIds: written, skipSpecialTokens: true), answer.stopReason)
        }
    }

    /// Answers `content` after hearing `samples` too.
    private func hear(_ content: String, samples: [Float], draft: (text: String, margin: Float?)?, maxTokens: Int, until: ContinuousClock.Instant?) async throws -> (text: String, stopReason: String) {
        guard let file = Self.hearingFile, samples.count <= Self.longestHearing else { throw RuntimeError.invalidRequest }
        beginCleanupUse()
        defer { endCleanupUse() }
        let model = try await cleanupModel()
        if hearing == nil { hearing = try GemmaAudio(file: file); limitWork() }
        return try await answer(content, samples: samples, draft: draft, maxTokens: maxTokens, until: until, from: model)
    }

    /// How the final transcription went, for measurements: windows decoded,
    /// decode passes they took, the temperature of the answers kept, the
    /// windows whose kept answer ran out of decoder positions, and the windows
    /// that held no speech. No text.
    static func decodeSummary(_ windows: [[WhisperModel.DecodeAttempt]]) -> [String: Any] {
        let kept = windows.compactMap(\.last).filter { !$0.discarded }
        return ["windows": windows.count,
                "passes": windows.reduce(0) { $0 + $1.count },
                "max_temperature": Double(kept.map(\.temperature).max() ?? 0),
                "limited": kept.filter(\.reachedLimit).count,
                "silent": windows.count - kept.count]
    }

    func handle(_ request: [String: Any]) async throws -> [String: Any] {
        guard let cmd = request["cmd"] as? String else { throw RuntimeError.invalidRequest }
        monitorMemoryPressure()
        let selected = request["engine"] as? String ?? Self.speechEngine
        switch cmd {
        case "ping": return ["ok": true, "runtime": "native-mlx"]
        case "stt_load":
            _ = try await loadWhisper(selected)
            return ["ok": true]
        case "stt":
            let parsing = ContinuousClock.now
            let samples = try Self.audio(request)
            if let seq = request["preview_seq"] as? Int {
                return preview(samples, engine: selected, seq: seq, request: request,
                               audioSeconds: Self.seconds(since: parsing))
            }
            let model = try await loadWhisper(selected)
            let result = try model.transcribe(samples, language: request["language"] as? String,
                initialPrompt: request["initial_prompt"] as? String, fallback: true)
            var reply: [String: Any] = ["ok": true, "text": result.text, "avg_logprob": result.avgLogprob,
                                        "language": result.language, "decode": Self.decodeSummary(result.windows)]
            if request["decode_detail"] as? Bool == true {
                reply["decode_detail"] = result.windows.map { $0.map { attempt -> [String: Any] in
                    ["temperature": Double(attempt.temperature), "tokens": attempt.tokens,
                     "avg_logprob": attempt.avgLogprob, "ratio": attempt.compressionRatio,
                     "limited": attempt.reachedLimit, "seconds": attempt.audioSeconds,
                     "discarded": attempt.discarded]
                } }
            }
            return reply
        case "generate":
            guard let content = request["content"] as? String else { throw RuntimeError.invalidRequest }
            let maxTokens = min(max((request["max_tokens"] as? Int) ?? 200, 1), Self.maxGenerationTokens)
            // Both cleanup (`cleanup_generation`) and voice editing (`transform_generation`)
            // refuse an answer that hit `max_tokens` before finishing, or came late.
            let until = (request["within"] as? Double).map { ContinuousClock.now + Duration.seconds($0) }
            let generation = request["pcm_b64"] == nil
                ? try await generate(content, draft: Self.draft(request), maxTokens: maxTokens, until: until)
                : try await hear(content, samples: Self.audio(request), draft: Self.draft(request), maxTokens: maxTokens, until: until)
            return ["ok": true, "generation": generation.text, "stop_reason": generation.stopReason]
        case "llm_warm":
            if let raw = request["recording_token"] as? String {
                guard let token = UUID(uuidString: raw) else { throw RuntimeError.invalidRequest }
                residency.reserveRecording(token)
                cleanupIdleTask?.cancel()
                cleanupIdleTask = nil
            }
            let content = request["content"] as? String ?? "hello"
            if request["background"] as? Bool == true {
                // Deduplicate repeated presses while a background load is active.
                if cleanupWarmTask == nil {
                    let loadOnly = request["load_only"] as? Bool == true
                    cleanupWarmTask = Task {
                        if loadOnly { try? await self.prewarmCleanup() }
                        else { _ = try? await self.generate(content); self.warmHearing() }
                        self.cleanupWarmTask = nil
                    }
                }
                return ["ok": true, "cleanup_warming": true]
            }
            if request["load_only"] as? Bool == true { try await prewarmCleanup() }
            else { _ = try await generate(content); warmHearing() }
            return ["ok": true, "cleanup_warming": false]
        case "llm_release_warm":
            guard let raw = request["recording_token"] as? String,
                  let token = UUID(uuidString: raw) else { throw RuntimeError.invalidRequest }
            residency.releaseRecording(token)
            scheduleCleanupEviction()
            return ["ok": true]
        case "llm_trim":
            trimCleanup()
            return ["ok": true, "cleanup_busy": residency.users > 0]
        case "memory_policy":
            guard let seconds = request["cleanup_idle_seconds"] as? Double,
                  seconds.isFinite, (0...3600).contains(seconds) else { throw RuntimeError.invalidRequest }
            cleanupIdleSeconds = seconds
            cleanupIdleTask?.cancel()
            cleanupIdleTask = nil
            scheduleCleanupEviction()
            return ["ok": true, "cleanup_idle_seconds": cleanupIdleSeconds]
        case "memory_status":
            return ["ok": true, "cleanup_resident": cleanup != nil,
                    "cleanup_users": residency.users, "cleanup_idle_seconds": cleanupIdleSeconds,
                    "cleanup_recordings": residency.recordings.count,
                    "mlx_active_bytes": Memory.activeMemory, "mlx_cache_bytes": Memory.cacheMemory]
        default: throw RuntimeError.invalidRequest
        }
    }

    /// Previews encode at least this much audio (seconds)…
    static let previewFloorSeconds = 10.0
    /// …or the audio plus this much silence, whichever is longer. Previews in the
    /// middle of a sentence are then about as close to the final text as with the
    /// full 30 s window, and take much less of the encoder's time.
    static let previewTailSeconds = 2.0

    /// Live preview: greedy, no temperature fallback, no prompt, and only on
    /// the engine already in memory — a preview never loads a model. The
    /// encoder runs on the audio there is, not a 30 s window (PreviewEncode).
    /// A cancel (see PreviewCancellation) stops it between tokens.
    /// `preview_floor` / `preview_tail` override the window (evaluation only;
    /// a floor of 30 is the full window every final pass uses).
    private func preview(_ samples: [Float], engine selected: String, seq: Int, request: [String: Any],
                         audioSeconds: Double) -> [String: Any] {
        let cancellation = PreviewCancellation.shared
        guard selected == Self.speechEngine, let whisper else { return ["ok": true, "text": "", "skipped": "notLoaded"] }
        let encode = WhisperModel.PreviewEncode(
            floorSeconds: (request["preview_floor"] as? Double).map { min(30, max(0, $0)) } ?? Self.previewFloorSeconds,
            tailSeconds: (request["preview_tail"] as? Double).map { min(30, max(0, $0)) } ?? Self.previewTailSeconds)
        var reply: [String: Any] = ["ok": true]
        do {
            let result = try whisper.transcribe(samples, language: nil, initialPrompt: nil, fallback: false,
                                                shouldStop: { cancellation.isCancelled(seq) }, preview: encode)
            reply["text"] = result.text
        } catch {
            // Cancelled, or a decode failure: either way nothing to show, and
            // the helper (with its loaded models) must stay up for the release.
            if cancellation.isCancelled(seq) { Memory.clearCache() }
            reply["text"] = ""
            reply["skipped"] = cancellation.isCancelled(seq) ? "cancelled" : "failed"
        }
        // Where the time went; never any text.
        reply["timings"] = ["audio": audioSeconds, "mel": encode.melSeconds, "encode": encode.encodeSeconds,
                            "decode": encode.decodeSeconds, "frames": Double(encode.encodedFrames),
                            "tokens": Double(encode.tokens), "repeat": encode.stoppedRepeat ? 1 : 0,
                            "limit": encode.stoppedLimit ? 1 : 0]
        return reply
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// The text most of the answer will be, and how much surer than of its words
    /// the model must be of others to write them, if it is to think twice.
    static func draft(_ request: [String: Any]) -> (text: String, margin: Float?)? {
        guard let text = request["draft"] as? String, !text.isEmpty else { return nil }
        return (text, (request["margin"] as? Double).flatMap { $0.isFinite ? Float($0) : nil })
    }

    static func audio(_ request: [String: Any]) throws -> [Float] {
        let samples: [Float]
        if let encoded = request["pcm_b64"] as? String, let bytes = Data(base64Encoded: encoded), bytes.count % 4 == 0, bytes.count <= 38_400_000 {
            samples = bytes.withUnsafeBytes { raw in
                stride(from: 0, to: raw.count, by: 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self))) }
            }
        } else if let filename = request["wav_path"] as? String {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: filename))
            guard file.length > 0, Double(file.length) / file.processingFormat.sampleRate <= 600,
                  let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
            else { throw RuntimeError.invalidAudio }
            try file.read(into: input)
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
            guard let converter = AVAudioConverter(from: input.format, to: format),
                  let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(ceil(Double(input.frameLength) * 16_000 / input.format.sampleRate) + 32))
            else { throw RuntimeError.invalidAudio }
            var supplied = false, error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if supplied { status.pointee = .endOfStream; return nil }
                supplied = true; status.pointee = .haveData; return input
            }
            if let error { throw error }
            guard let channel = output.floatChannelData?[0] else { throw RuntimeError.invalidAudio }
            samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        } else { throw RuntimeError.invalidAudio }
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else { throw RuntimeError.invalidAudio }
        return samples
    }
}
