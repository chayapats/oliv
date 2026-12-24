import XCTest
@testable import OLIV

/// Holding the key before OLIV X1 can write says so, and records nothing.
@MainActor
final class SetupNoticeTests: XCTestCase {
    func testAPressWithoutASetupRecordsNothingAndTriesAgain() {
        let worker = CaptureWorker(start: { _, _ in XCTFail("no microphone") },
                                   stop: { CapturedAudio(samples: [], stats: nil) }, close: {})
        let state = AppState()
        let controller = DictationController(appState: state, captureWorker: worker)
        var retries = 0
        controller.pressBlocked = { HomeState.cannotStart.pressNotice(total: 1) }
        controller.retrySetup = { retries += 1 }
        controller.handlePress()
        XCTAssertEqual(state.status, .idle)
        XCTAssertEqual(retries, 1)
        controller.stop()
    }

    func testNoticeForEachStateOfTheModel() {
        for state in [ModelStoreState.missing, .downloading(received: 1, total: 4), .paused(received: 1, total: 4),
                      .verifying, .failed(.server(401)), .failed(.offline)] {
            XCTAssertNotNil(HomeState.model(state).pressNotice(total: 4), "\(state)")
        }
        XCTAssertNotNil(HomeState.cannotStart.pressNotice(total: 4))
        XCTAssertNil(HomeState.ready.pressNotice(total: 4))
    }

    /// The model is here but OLIV's programs do not run: Home says it, offers
    /// one more try, and a server is not held up by it.
    func testAModelThatCanNotStartIsAStateOfItsOwn() {
        func state(_ place: DictationPlace, _ model: ModelStoreState) -> HomeState {
            .current(missing: [], place: place, model: model, cannotStart: true, serverHost: "oliv.example.com",
                     serverSet: true, serverUnreachable: false, listening: true)
        }
        XCTAssertEqual(state(.thisMac, .ready), .cannotStart)
        XCTAssertEqual(state(.thisMac, .missing), .model(.missing))
        XCTAssertEqual(state(.server, .ready), .ready)
        XCTAssertEqual(HomeState.cannotStart.action(total: 1)?.action, .startAgain)
        XCTAssertFalse(HomeState.cannotStart.works)
    }
}
