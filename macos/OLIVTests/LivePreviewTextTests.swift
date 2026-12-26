import XCTest
@testable import OLIV

/// Settled and tentative words (#46), and the tail of a line.
final class LivePreviewLineTests: XCTestCase {
    func testWithNothingToAgreeWithEverythingIsTentative() {
        XCTAssertEqual(LivePreview.line(previous: nil, current: "สวัสดีครับ"),
                       LivePreviewLine(settled: "", tentative: "สวัสดีครับ"))
        XCTAssertEqual(LivePreview.line(previous: "", current: "hello"),
                       LivePreviewLine(settled: "", tentative: "hello"))
    }

    func testOnlyWholeWordsBothPreviewsAgreeOnSettle() {
        // Both start "deploy the new…": "new" is only half of "newest".
        XCTAssertEqual(LivePreview.line(previous: "deploy the new", current: "deploy the newest build"),
                       LivePreviewLine(settled: "deploy the", tentative: " newest build"))
        // Thai has no spaces: the word breaker still keeps "ครับ" whole.
        XCTAssertEqual(LivePreview.line(previous: "สวัสดีคะ", current: "สวัสดีครับ"),
                       LivePreviewLine(settled: "สวัสดี", tentative: "ครับ"))
    }

    func testAgreementToTheEndSettlesEverything() {
        XCTAssertEqual(LivePreview.line(previous: "ช่วย deploy ให้หน่อย", current: "ช่วย deploy"),
                       LivePreviewLine(settled: "ช่วย deploy", tentative: ""))
        XCTAssertEqual(LivePreview.line(previous: "same words", current: "same words"),
                       LivePreviewLine(settled: "same words", tentative: ""))
    }

    func testAChangedStartSettlesNothing() {
        XCTAssertEqual(LivePreview.line(previous: "พรุ่งนี้ประชุม", current: "วันนี้ประชุม"),
                       LivePreviewLine(settled: "", tentative: "วันนี้ประชุม"))
    }

    func testWhenTheWindowSlidTheAgreementStartsLaterInThePreviousPreview() {
        XCTAssertEqual(LivePreview.line(previous: "one two three four", current: "three four five"),
                       LivePreviewLine(settled: "three four", tentative: " five"))
    }

    func testTheTailOfALineKeepsWhatIsLeftOfEachPart() {
        let short = LivePreviewLine(settled: "  ช่วย deploy", tentative: " เวอร์ชันใหม่ \n")
        XCTAssertEqual(LivePreview.tail(short), LivePreviewLine(settled: "ช่วย deploy", tentative: " เวอร์ชันใหม่"))

        let words = (1...40).map { "word\($0)" }
        let settled = words.prefix(36).joined(separator: " "), tentative = " " + words.suffix(4).joined(separator: " ")
        let cut = LivePreview.tail(LivePreviewLine(settled: settled, tentative: tentative), limit: 40)
        XCTAssertTrue(cut.settled.hasPrefix("…"), "\(cut)")
        XCTAssertEqual(cut.tentative, tentative)
        XCTAssertLessThanOrEqual(cut.text.count, 40)
        XCTAssertEqual(cut.text, LivePreview.tail(settled + tentative, limit: 40), "the same cut as plain text")

        // The cut took every settled word: the ellipsis goes on the tentative part.
        let mostlyNew = LivePreview.tail(LivePreviewLine(settled: "old", tentative: " " + words.joined(separator: " ")),
                                         limit: 30)
        XCTAssertEqual(mostlyNew.settled, "")
        XCTAssertTrue(mostlyNew.tentative.hasPrefix("…"), "\(mostlyNew)")
    }

    func testThaiMarksNeverLoseTheirConsonantAtTheSettledEdge() {
        let settled = String(repeating: "กี่ญั้ฤๅปุ่ ", count: 10)
        let tentative = "ผู้ใหญ่ปู่ย่า"
        for limit in 5...40 {
            let cut = LivePreview.tail(LivePreviewLine(settled: settled, tentative: tentative), limit: limit)
            XCTAssertLessThanOrEqual(cut.text.count, limit)
            for part in [cut.settled, cut.tentative] where !part.isEmpty {
                let first = part.unicodeScalars.first!
                XCTAssertNotEqual(first.properties.generalCategory, .nonspacingMark, "limit \(limit): \(cut)")
            }
            XCTAssertTrue((settled + tentative).hasSuffix(cut.text.replacingOccurrences(of: "…", with: "")), "\(cut)")
        }
    }
}

/// The `preview` request and reply (#46).
final class LivePreviewRequestTests: XCTestCase {
    func testThePreviewCarriesTheDictationsCleanupOptionsButNoScreenNames() {
        var options = DictationOptions(cleanup: true, removeFillers: true, thaiFormat: true,
                                       dictionary: [DictionaryEntry(word: "Grafana", correction: "กราฟาน่า")])
        options.screenText = ["on screen"]
        let body = SidecarClient.previewBody(engine: "typhoon-turbo-mlx", pcmB64: "AAAA", seq: 7, cleanup: options)
        XCTAssertEqual(body["cmd"] as? String, "preview")
        XCTAssertEqual(body["preview_seq"] as? Int, 7)
        XCTAssertEqual(body["pcm_b64"] as? String, "AAAA")
        XCTAssertEqual(body["light_cleanup"] as? Bool, true)
        XCTAssertEqual(body["cleanup"] as? Bool, true)
        XCTAssertEqual(body["thai_format"] as? Bool, true)
        XCTAssertEqual(body["remove_fillers"] as? Bool, true)
        XCTAssertEqual((body["dictionary"] as? [[String: Any]])?.first?["word"] as? String, "Grafana")
        XCTAssertNil(body["screen_text"])

        let raw = SidecarClient.previewBody(engine: "typhoon-turbo-mlx", pcmB64: "AAAA", seq: 8, cleanup: nil)
        XCTAssertEqual(Set(raw.keys), ["cmd", "engine", "pcm_b64", "preview_seq"])
    }

    func testTheReplysTimingsAndRawTextAreRead() {
        let result = SidecarClient.previewResult([
            "ok": true, "text": "deploy เสร็จ", "raw": "ดีพลอย เสร็จ", "t_sidecar": 0.2, "t_stt": 0.19, "t_clean": 0.001,
            "timings": ["mel": 0.002, "encode": 0.08, "decode": 0.1, "frames": 800],
        ])
        XCTAssertEqual(result.text, "deploy เสร็จ")
        XCTAssertEqual(result.raw, "ดีพลอย เสร็จ")
        XCTAssertNil(result.skipped)
        XCTAssertEqual(result.timings["sidecar"], 0.2)
        XCTAssertEqual(result.timings["encode"], 0.08)
        XCTAssertEqual(result.timings["frames"], 800)
        let skipped = SidecarClient.previewResult(["ok": true, "text": "", "skipped": "cancelled"])
        XCTAssertEqual(skipped.skipped, "cancelled")
        XCTAssertEqual(skipped.timings, [:])
    }
}

/// The inference helper's preview-only encode length and decode guards
/// (OLIVInference/Whisper/PreviewDecodeGuard.swift, compiled into the tests).
final class PreviewDecodeGuardTests: XCTestCase {
    func testTheEncoderRunsOnTheAudioThereIsNotThe30SecondWindow() {
        // A floor of 30 s is the full window, whatever the audio.
        for content in [1, 300, 2999, 3000] {
            XCTAssertEqual(PreviewDecodeGuard.encoderFrames(content: content, floorSeconds: 30, tailSeconds: 0), 3000)
        }
        // max(audio + tail, floor), in whole half seconds, at most 30 s.
        XCTAssertEqual(PreviewDecodeGuard.encoderFrames(content: 300, floorSeconds: 8, tailSeconds: 1), 800)
        XCTAssertEqual(PreviewDecodeGuard.encoderFrames(content: 750, floorSeconds: 8, tailSeconds: 1), 850)
        XCTAssertEqual(PreviewDecodeGuard.encoderFrames(content: 301, floorSeconds: 0, tailSeconds: 0), 350)
        XCTAssertEqual(PreviewDecodeGuard.encoderFrames(content: 2950, floorSeconds: 8, tailSeconds: 1), 3000)
        XCTAssertEqual(PreviewDecodeGuard.encoderFrames(content: 0, floorSeconds: 0, tailSeconds: 0), 50)
    }

    func testTheTokenLimitGrowsWithTheAudio() {
        XCTAssertEqual(PreviewDecodeGuard.tokenLimit(audioFrames: 100), 49)    // 1 s
        XCTAssertEqual(PreviewDecodeGuard.tokenLimit(audioFrames: 1200), 324)  // 12 s
    }

    func testASentenceSaidAgainIsCutWhereTheRepeatStarts() {
        let ts = 50_000                      // timestamps from here up
        let sentence = Array(100..<112)      // 12 text tokens
        let tokens = [ts] + sentence + [ts + 50, ts + 50] + sentence.prefix(10)
        XCTAssertEqual(PreviewDecodeGuard.repeatStart(tokens, timestampBegin: ts, span: 10), 15)
        // Fewer than `span` tokens again, or text that never repeats: go on.
        XCTAssertNil(PreviewDecodeGuard.repeatStart([ts] + sentence + [ts + 50, ts + 50] + sentence.prefix(9),
                                                    timestampBegin: ts, span: 10))
        XCTAssertNil(PreviewDecodeGuard.repeatStart([ts] + Array(100..<140), timestampBegin: ts, span: 10))
        // Only checked when a text token was just added.
        XCTAssertNil(PreviewDecodeGuard.repeatStart(tokens + [ts + 60], timestampBegin: ts, span: 10))
    }

    func testFullTranscriptionUsesFullDecoderWindowAndCompactCrossChunkPrompt() {
        // Chunk 1 with no initial prompt: all 448 - 3 = 445 positions available
        // (previously capped artificially at 448 / 2 = 224, truncating ~20 s Thai).
        XCTAssertEqual(WhisperDecodeBudget.tokenLimit(maxTargetPositions: 448, prefixCount: 3), 445)
        // Live previews still respect their tighter per-audio token cap.
        XCTAssertEqual(WhisperDecodeBudget.tokenLimit(maxTargetPositions: 448, prefixCount: 3, previewLimit: 80), 80)
        XCTAssertEqual(WhisperDecodeBudget.tokenLimit(maxTargetPositions: 448, prefixCount: 400, previewLimit: 80), 48)

        // Chunk 2+: keep only the trailing 64 tokens from prior chunks so ~380
        // positions remain available for decoding the next 30 s window.
        let prior = Array(1...300)[...]
        let keptSubsequent = WhisperDecodeBudget.promptTokens(
            from: prior, maxTargetPositions: 448, basePrefixCount: 3, isInitialChunk: false)
        XCTAssertEqual(Array(keptSubsequent), Array(237...300))
        XCTAssertEqual(
            WhisperDecodeBudget.tokenLimit(maxTargetPositions: 448, prefixCount: 1 + keptSubsequent.count + 3),
            380)

        // Chunk 1 with a long initial prompt keeps its leading (starred) tokens.
        let keptInitial = WhisperDecodeBudget.promptTokens(
            from: prior, maxTargetPositions: 448, basePrefixCount: 3, isInitialChunk: true)
        XCTAssertEqual(Array(keptInitial), Array(1...96))
        XCTAssertEqual(
            WhisperDecodeBudget.tokenLimit(maxTargetPositions: 448, prefixCount: 1 + keptInitial.count + 3),
            348)
    }

    func testAnAnswerThatFillsTheDecoderHasRunOutOfPositions() {
        // The model writes its end of text at the last of the 448 positions,
        // after 444 tokens in a first window and 379 in a later one.
        XCTAssertTrue(WhisperDecodeBudget.ranOut(maxTargetPositions: 448, prefixCount: 3, tokens: 444))
        XCTAssertTrue(WhisperDecodeBudget.ranOut(maxTargetPositions: 448, prefixCount: 68, tokens: 379))
        XCTAssertTrue(WhisperDecodeBudget.ranOut(maxTargetPositions: 448, prefixCount: 3, tokens: 445))
        // One token fewer and the ending is the speaker's.
        XCTAssertFalse(WhisperDecodeBudget.ranOut(maxTargetPositions: 448, prefixCount: 3, tokens: 443))
        XCTAssertFalse(WhisperDecodeBudget.ranOut(maxTargetPositions: 448, prefixCount: 68, tokens: 378))
    }

    func testAWindowThatRanOutIsDecodedAgainShorterAndEndsInAPause() {
        XCTAssertEqual(WhisperDecodeBudget.shorterSpan(3000), 2000)
        XCTAssertEqual(WhisperDecodeBudget.shorterSpan(2000), 1333)
        XCTAssertEqual(WhisperDecodeBudget.shorterSpan(600), WhisperDecodeBudget.shortestSpan)
        XCTAssertEqual(WhisperDecodeBudget.shorterSpan(WhisperDecodeBudget.shortestSpan), WhisperDecodeBudget.shortestSpan)

        // Five seconds of speech with a 0.3 s pause from 3.0 s: the window ends inside it.
        var levels = [Float](repeating: 1, count: 500)
        for frame in 300..<330 { levels[frame] = 0 }
        XCTAssertTrue((300..<330).contains(WhisperDecodeBudget.quietest(levels)))
        // A dip shorter than a fifth of a second loses to a real pause.
        for frame in 100..<105 { levels[frame] = -1 }
        XCTAssertTrue((300..<330).contains(WhisperDecodeBudget.quietest(levels)))
        // Too little audio to look for a pause in: all of it.
        XCTAssertEqual(WhisperDecodeBudget.quietest([1, 1, 1]), 3)
    }

    func testTheLastWindowIsNotLeftTooShortToTranscribe() {
        // What is left fits one window: all of it.
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 2900, span: 3000), 2900)
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 3000, span: 3000), 3000)
        // 30.36 s: a full window would leave 0.36 s, so this one stops by 25.36 s.
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 3036, span: 3000), 2536)
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 3499, span: 3000), 2999)
        // 5 s or more would be left: a full window, as before.
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 3500, span: 3000), 3000)
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 9000, span: 3000), 3000)
        // The same after windows were shortened.
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 2100, span: 2000), 1600)
        XCTAssertEqual(WhisperDecodeBudget.mostFrames(left: 800, span: 500), 400)
    }
}

/// The check that sends a Whisper window back for another decode pass.
final class WhisperRepetitionTests: XCTestCase {
    /// About 25 s of ordinary continuous Thai, nothing repeated.
    private let thai = "วันนี้ขอสรุปงานของทีมให้ฟังสั้นๆ นะครับ เมื่อเช้าเราย้ายข้อมูลลูกค้าทั้งหมดไปไว้บนเครื่องใหม่เรียบร้อยแล้ว "
        + "ระหว่างทางเจอปัญหาเล็กน้อยเรื่องสิทธิ์การเข้าถึงไฟล์ แต่แก้เสร็จก่อนเที่ยง ช่วงบ่ายฝ่ายออกแบบส่งหน้าจอชุดใหม่มาให้ดู "
        + "ซึ่งโดยรวมอ่านง่ายขึ้นมาก เหลือแค่ปรับขนาดตัวอักษรบนมือถือให้ใหญ่ขึ้นอีกนิด พรุ่งนี้เราจะเริ่มทดสอบกับผู้ใช้จริงห้าคน "
        + "แล้วเก็บความเห็นกลับมาคุยกันอีกครั้งตอนสิ้นสัปดาห์ ถ้าไม่มีอะไรติดขัดก็น่าจะเปิดให้ทุกคนใช้ได้ภายในต้นเดือนหน้าครับ"

    private func utf8Ratio(_ text: String) throws -> Double {
        let compressed = try (Data(text.utf8) as NSData).compressed(using: .zlib)
        return Double(text.utf8.count) / Double(max(1, compressed.length))
    }

    func testCorrectLongThaiIsNotTakenForARepetitionLoop() throws {
        XCTAssertGreaterThan(thai.unicodeScalars.count, 400)
        // The reference's byte measure fails correct Thai of this length…
        XCTAssertGreaterThan(try utf8Ratio(thai), WhisperRepetition.threshold)
        // …one byte a character does not.
        XCTAssertLessThan(try WhisperRepetition.compressionRatio(thai), 1.9)
    }

    func testARepeatedThaiPhraseIsStillCaught() throws {
        let loop = String(repeating: "ขอบคุณที่รับชมครับ ", count: 20)
        XCTAssertGreaterThan(try WhisperRepetition.compressionRatio(loop), 2 * WhisperRepetition.threshold)
        // A sentence said over and over for a whole window.
        let sentence = String(repeating: "เดี๋ยวผมส่งรายงานให้ภายในวันนี้นะครับ ", count: 9)
        XCTAssertGreaterThan(try WhisperRepetition.compressionRatio(sentence), WhisperRepetition.threshold)
    }

    /// Somebody who says one sentence again and again is heard once: the first
    /// answer leaves no loop by itself.
    func testARepeatedSentenceThatEndsIsNoLoop() {
        XCTAssertFalse(WhisperRepetition.isLoop(ratio: 2.54, temperature: 0, reachedLimit: false))
        XCTAssertTrue(WhisperRepetition.isLoop(ratio: 3.35, temperature: 0, reachedLimit: true))
        XCTAssertTrue(WhisperRepetition.isLoop(ratio: 3.17, temperature: 0.2, reachedLimit: false))
        XCTAssertFalse(WhisperRepetition.isLoop(ratio: 1.5, temperature: 0.2, reachedLimit: true))
    }

    func testEnglishKeepsTheReferenceNumber() throws {
        let english = "Please restart the staging server after lunch and watch the error rate for an hour, "
            + "then write down what you saw and tell the team whether we can ship on Thursday."
        XCTAssertEqual(WhisperRepetition.bytes(english), Array(english.utf8))
        XCTAssertEqual(try WhisperRepetition.compressionRatio(english), try utf8Ratio(english))
        let loop = String(repeating: "Thank you. ", count: 30)
        XCTAssertGreaterThan(try WhisperRepetition.compressionRatio(loop), WhisperRepetition.threshold)
    }

    func testEachCharacterCostsOneByteAndMixedTextKeepsItsAscii() {
        let mixed = "เช็ค log ใน Grafana"
        let bytes = WhisperRepetition.bytes(mixed)
        XCTAssertEqual(bytes.count, mixed.unicodeScalars.count)
        XCTAssertEqual(bytes.filter { $0 < 128 }, Array(" log  Grafana".utf8))
        // เ ช ็ ค, then ใ น: six different Thai characters, numbered as they appear.
        XCTAssertEqual(bytes.filter { $0 >= 128 }, [128, 129, 130, 131, 132, 133])
    }

    func testAScriptWithTooManyCharactersKeepsUtf8() {
        let many = String(String.UnicodeScalarView((0..<200).compactMap { Unicode.Scalar(0x4E00 + $0) }))
        XCTAssertEqual(WhisperRepetition.bytes(many), Array(many.utf8))
    }
}

