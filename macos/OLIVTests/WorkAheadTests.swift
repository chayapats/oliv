import XCTest
@testable import OLIV

/// A recording that grows, and a worker that finishes what it is told to.
private final class FakeRecording: @unchecked Sendable {
    private let lock = NSLock()
    private var length = 0
    private var asked = [(count: Int, start: Float, first: Bool)]()
    var answer: (_ count: Int) throws -> Int = { $0 }

    func grow(to seconds: Double) { lock.lock(); length = Int(seconds * 16_000); lock.unlock() }
    var log: [(count: Int, start: Float, first: Bool)] { lock.lock(); defer { lock.unlock() }; return asked }

    /// Every sample says where in the recording it is.
    func copy(from: Int, into buffer: inout [Float]) -> (copied: Int, left: Int) {
        lock.lock(); defer { lock.unlock() }
        let left = max(0, length - from), count = min(left, buffer.count)
        for i in 0..<count { buffer[i] = Float(from + i) }
        return (count, left)
    }

    func hooks() -> WorkAhead.Hooks {
        .init(copy: { [self] in copy(from: $0, into: &$1) }, work: { [self] samples, first in
            lock.lock(); asked.append((samples.count, samples[0], first)); lock.unlock()
            return try answer(samples.count)
        })
    }
}

final class WorkAheadTests: XCTestCase {
    private func wait(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("nothing happened") }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    func testEveryPartIsSentOnceMoreThanOneIsThereAndTheNextFollowsIt() {
        let recording = FakeRecording(), work = WorkAhead(turn: ModelTurn(), hooks: recording.hooks())
        recording.answer = { _ in 250_000 }
        recording.grow(to: 28)
        work.start(tick: 0.005)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(recording.log.isEmpty, "what can be heard at once is not cut")

        recording.grow(to: 30)
        wait { recording.log.count == 1 }
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(recording.log.count, 1)
        recording.grow(to: 62)                               // a slow Mac: much was said meanwhile
        wait { recording.log.count == 3 }
        Thread.sleep(forTimeInterval: 0.05)
        work.stop()
        XCTAssertEqual(recording.log.map(\.first), [true, false, false])
        XCTAssertEqual(recording.log.map(\.start), [0, 250_000, 500_000])
        XCTAssertEqual(recording.log.map(\.count), Array(repeating: 28 * 16_000 + 1, count: 3))
    }

    func testAFailureEndsIt() {
        let recording = FakeRecording(), work = WorkAhead(turn: ModelTurn(), hooks: recording.hooks())
        recording.answer = { _ in throw SidecarError.timeout("") }
        recording.grow(to: 40)
        work.start(tick: 0.005)
        wait { recording.log.count == 1 }
        recording.grow(to: 80)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(recording.log.count, 1)
    }

    func testItWaitsForThePreviewAndPreviewsWaitForIt() {
        let recording = FakeRecording(), turn = ModelTurn(), work = WorkAhead(turn: turn, hooks: recording.hooks())
        recording.grow(to: 40)
        XCTAssertTrue(turn.take())
        work.start(tick: 0.005)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertTrue(recording.log.isEmpty, "a preview is being written")

        let busy = DispatchSemaphore(value: 0)
        recording.answer = { busy.wait(); return $0 }
        turn.give()
        wait { recording.log.count == 1 }
        XCTAssertFalse(turn.take(), "a preview now would look slow")
        work.stop()                                          // does not wait
        busy.signal()
        wait { turn.take() }
    }

    func testNoPreviewWhileAPartIsWorkedOn() {
        let turn = ModelTurn(), started = DispatchSemaphore(value: 0)
        let session = LivePreviewSession(pacer: LivePreviewPacer(), turn: turn, hooks: .init(
            latestSamples: { buffer in (buffer.count, 32_000) },
            transcribe: { _, _ in started.signal(); return LivePreviewResult(text: "words", skipped: nil) },
            cancel: { _ in }, show: { _, _ in }), tick: 0.005, windowSamples: 16)
        XCTAssertTrue(turn.take())
        session.start()
        XCTAssertEqual(started.wait(timeout: .now() + 0.2), .timedOut)
        turn.give()
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        wait { turn.take() }
        session.stop()
    }

    /// The worker uses its work only for a dictation that asks for the same.
    func testTheRequestIsTheDictationsOwn() throws {
        let options = DictationOptions(cleanup: true, removeFillers: true, replacements: ["a": "b"], vocabulary: ["Grafana"],
                                       formatCommands: true, thaiFormat: true, screenText: ["Loki"], smart: true)
        var ahead = SidecarClient.aheadBody(engine: "e", pcmB64: "x", options: options, first: true)
        XCTAssertEqual(ahead.removeValue(forKey: "first") as? Bool, true)
        XCTAssertEqual(ahead.updateValue("dictate", forKey: "cmd") as? String, "ahead")
        let dictate = SidecarClient.dictateBody(engine: "e", pcmB64: "x", cleanup: true, removeFillers: true, replacements: ["a": "b"],
                                                vocabulary: ["Grafana"], formatCommands: true, thaiFormat: true,
                                                screenText: ["Loki"], smart: true)
        XCTAssertEqual(ahead as NSDictionary, dictate as NSDictionary)
        XCTAssertNil(SidecarClient.aheadBody(engine: "e", pcmB64: "x", options: options, first: false)["first"])
    }
}

@MainActor
final class WorkAheadControllerTests: XCTestCase {
    private func controller(engine: String, asked: @escaping (Int) -> Void) -> DictationController {
        let worker = CaptureWorker(start: { _, _ in }, stop: { CapturedAudio(samples: [], stats: nil) }, close: {},
                                   isDeviceLive: { true }, samplesFrom: { from, buffer in
            let left = 640_000 - from
            return (min(left, buffer.count), left)
        })
        let controller = DictationController(appState: AppState(), captureWorker: worker)
        controller.sttEngine = engine
        controller.aheadWorker = { samples, _, _ in asked(samples.count); return samples.count }
        return controller
    }

    func testALongDictationOnThisMacIsWorkedOnWhileTheKeyIsHeld() async {
        let asked = expectation(description: "worked ahead")
        asked.assertForOverFulfill = false
        let controller = controller(engine: OLIVSettings.Engine.turbo.id) { XCTAssertEqual($0, WorkAhead.longest + 1); asked.fulfill() }
        controller.handlePress()
        await fulfillment(of: [asked], timeout: 5)
        controller.stop()
    }

    func testNothingGoesToAServerBeforeTheRelease() async {
        let controller = controller(engine: OLIVAPIClient.engineID) { _ in XCTFail("worked ahead for a server") }
        controller.handlePress()
        try? await Task.sleep(for: .milliseconds(500))
        controller.stop()
    }
}
