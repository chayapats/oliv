// The one window's decisions: what Home says in each state and which button it
// offers, who sees which first-run steps, and how the window comes and goes.
// No window is put on the screen, no real settings and no network.

import SwiftUI
import XCTest
@testable import OLIV

final class HomeStateTests: XCTestCase {
    private func state(missing: [PermissionKind] = [], place: DictationPlace = .thisMac, model: ModelStoreState = .ready,
                       host: String? = nil, serverSet: Bool = false, unreachable: Bool = false,
                       listening: Bool = true) -> HomeState {
        .current(missing: missing, place: place, model: model, serverHost: host, serverSet: serverSet,
                 serverUnreachable: unreachable, listening: listening)
    }

    private static let total: Int64 = 4_003_594_557
    private static let modelStates: [ModelStoreState] = [
        .missing, .downloading(received: 2_345_000_000, total: total), .paused(received: 2_345_000_000, total: total),
        .verifying, .failed(.offline), .failed(.server(503)),
        .failed(.notEnoughSpace(needed: total, free: 1_250_000_000)), .failed(.damaged), .failed(.cannotWrite),
    ]
    private static let problems: [HomeState] = PermissionKind.allCases.map(HomeState.permission)
        + modelStates.map(HomeState.model) + [.paused, .reopening, .serverNotSet, .serverUnreachable(host: "oliv.example.com")]

    func testReadyOnlyWhenNothingIsInTheWay() {
        XCTAssertEqual(state(), .ready)
        XCTAssertEqual(state(listening: false), .paused)
        XCTAssertEqual(state(place: .server, model: .missing, host: "oliv.example.com", serverSet: true), .ready)
    }

    func testTheFirstThingInTheWayIsShown() {
        // Asked for in the order of the first run, so that one restart does.
        XCTAssertEqual(state(missing: [.inputMonitoring, .accessibility], model: .missing), .permission(.accessibility))
        XCTAssertEqual(state(missing: [.inputMonitoring], model: .missing), .permission(.inputMonitoring))
        XCTAssertEqual(state(missing: PermissionKind.allCases), .permission(.microphone))
        XCTAssertEqual(state(model: .missing, listening: false), .model(.missing))
        // Without a model nothing works; without Accessibility the text can be copied.
        XCTAssertEqual(state(missing: [.accessibility], model: .missing), .model(.missing))
        XCTAssertEqual(state(missing: [.accessibility], listening: false), .permission(.accessibility))
        // A running download is news; the permission can wait until it is asked for.
        let downloading = ModelStoreState.downloading(received: 1, total: 2)
        XCTAssertEqual(state(missing: [.accessibility], model: downloading), .model(downloading))
    }

    func testTheModelDoesNotMatterWithAServerNorTheServerWithoutOne() {
        XCTAssertEqual(state(place: .server, model: .missing), .serverNotSet)
        XCTAssertEqual(state(place: .server, host: "oliv.example.com", serverSet: true, unreachable: true),
                       .serverUnreachable(host: "oliv.example.com"))
        XCTAssertEqual(state(host: "oliv.example.com", serverSet: true, unreachable: true), .ready)
    }

    func testEveryProblemSaysWhatToDoAndHasOneButton() {
        for problem in Self.problems {
            XCTAssertFalse(problem.title.isEmpty)
            XCTAssertFalse(problem.detail(total: Self.total)?.isEmpty ?? true, "\(problem) needs a detail")
            if problem == .model(.verifying) {
                XCTAssertNil(problem.action(total: Self.total), "nothing to press while the files are checked")
            } else {
                XCTAssertNotNil(problem.action(total: Self.total), "\(problem) needs a button")
            }
        }
        XCTAssertNil(HomeState.ready.detail(total: Self.total))
        XCTAssertNil(HomeState.ready.action(total: Self.total))
    }

    func testTheButtonSolvesTheProblem() {
        XCTAssertEqual(HomeState.paused.action(total: 0)?.action, .listen)
        XCTAssertEqual(HomeState.permission(.accessibility).action(total: 0)?.action, .allow(.accessibility))
        XCTAssertEqual(HomeState.model(.missing).action(total: Self.total)?.action, .download)
        XCTAssertEqual(HomeState.model(.missing).action(total: Self.total)?.title, "Download (4.0 GB)")
        XCTAssertEqual(HomeState.model(.downloading(received: 1, total: 2)).action(total: 2)?.action, .pauseDownload)
        XCTAssertEqual(HomeState.model(.paused(received: 1, total: 2)).action(total: 2)?.action, .download)
        for failure in Self.modelStates.dropFirst(4) {
            XCTAssertEqual(HomeState.model(failure).action(total: 2)?.action, .download)
        }
        XCTAssertEqual(HomeState.serverNotSet.action(total: 0)?.action, .serverSettings)
        XCTAssertEqual(HomeState.serverUnreachable(host: "a").action(total: 0)?.action, .askServerAgain)
    }

    /// One name for the model everywhere, and no shop talk.
    func testNoEngineNamesOrJargon() {
        let texts = Self.problems.flatMap { problem in
            [problem.title, problem.detail(total: Self.total) ?? "", problem.action(total: Self.total)?.title ?? "",
             problem.pressNotice(total: Self.total)?.text ?? ""]
        } + [DictationMode.dictate, .translate, .command].flatMap { [$0.listeningLabel, $0.processingLabel] }
        for text in texts {
            for word in ["Typhoon", "Lomasub", "Gemma", "E2B", "polisher", "sidecar", "MLX", "engine", "Groq"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "“\(text)” says “\(word)”")
            }
        }
    }

    func testAPressIsRefusedOnlyWhenNothingCouldComeOfIt() {
        for problem in Self.problems {
            let notice = problem.pressNotice(total: Self.total)
            switch problem {
            case .permission(.microphone), .model, .serverNotSet: XCTAssertNotNil(notice, "\(problem)")
            // The text can still be copied; the server may be back; pausing is not a problem.
            default: XCTAssertNil(notice, "\(problem)")
            }
        }
        let notice = HomeState.model(.downloading(received: 2_345_000_000, total: Self.total)).pressNotice(total: Self.total)
        XCTAssertEqual(notice?.title, "Downloading OLIV X1")
        XCTAssertEqual(notice?.text, "2.3 of 4.0 GB")
    }

    func testMenuLine() throws {
        let key = HotkeyChord.default
        XCTAssertEqual(MenuContentView.statusLine(.idle, .ready, key: key), "Ready · hold Right ⌥")
        XCTAssertEqual(MenuContentView.statusLine(.idle, .paused, key: key), "Paused")
        XCTAssertEqual(MenuContentView.statusLine(.recording, .ready, key: key), "Listening")
        XCTAssertEqual(MenuContentView.statusLine(.processing, .ready, key: key), "Writing it down…")
        XCTAssertEqual(MenuContentView.statusLine(.idle, .ready, key: nil), "Ready")
    }

    func testIconTellsAProblemFromAPause() {
        XCTAssertEqual(HomeState.ready.symbolName, DictationStatus.idle.symbolName)
        XCTAssertEqual(Set([HomeState.ready, .paused, .serverNotSet, .model(.verifying)].map(\.symbolName)).count, 4)
    }

    func testSoundLineNamesTheServer() {
        XCTAssertEqual(MainWindowView.soundLine(place: .thisMac, host: "oliv.example.com"), "Your voice stays on this Mac")
        XCTAssertEqual(MainWindowView.soundLine(place: .server, host: "oliv.example.com"), "Your voice goes to oliv.example.com")
        XCTAssertEqual(MainWindowView.soundLine(place: .server, host: nil), "No server yet")
    }
}

final class ByteTextTests: XCTestCase {
    func testSizesAreRoundedDown() {
        XCTAssertEqual(ByteText.size(4_003_594_557), "4.0 GB")
        XCTAssertEqual(ByteText.size(3_999_999_999), "3.9 GB")
        XCTAssertEqual(ByteText.size(350_400_000), "350 MB")
        XCTAssertEqual(ByteText.size(-1), "0 MB")
    }

    func testProgressNeverClaimsMoreThanThereIs() {
        XCTAssertEqual(ByteText.progress(2_345_000_000, of: 4_003_594_557), "2.3 of 4.0 GB")
        XCTAssertEqual(ByteText.progress(3_999_000_000, of: 4_003_594_557), "3.9 of 4.0 GB")
        XCTAssertEqual(ByteText.progress(80_000_000, of: 4_003_594_557), "80 MB of 4.0 GB")
        XCTAssertEqual(DownloadMessage(.downloading(received: 0, total: 0), total: 0).fraction, 0)
    }
}

final class KeyLabelTests: XCTestCase {
    func testTheKeyIsNamedWithItsSide() {
        XCTAssertEqual(HotkeyKey.rightOption.capLabel, "⌥ Right Option")
        XCTAssertEqual(HotkeyKey.leftOption.shortLabel, "Left ⌥")
        XCTAssertEqual(HotkeyKey.f19.capLabel, "F19")
        XCTAssertEqual(HotkeyChord(keys: [.rightCommand, .f19]).shortLabel, "Right ⌘ + F19")
        // A recorded key is the same key as the preset.
        XCTAssertEqual(HotkeyKey.modifierKey(keyCode: 0x3D).capLabel, "⌥ Right Option")
    }

    func testAShortLastWordNeverWrapsAlone() {
        XCTAssertEqual(KeyLine.pieces(" while you speak, then let go"),
                       ["while", "you", "speak,", "then", "let\u{00A0}go"])
        XCTAssertEqual(KeyLine.pieces(" and speak"), ["and", "speak"])
        XCTAssertEqual(KeyLine.pieces("go"), ["go"])
        XCTAssertEqual(KeyLine.pieces(""), [])
    }
}

final class HUDNoticeTests: XCTestCase {
    /// Every notice about a problem says what happened and what to do next.
    func testProblemsSayWhatToDoNext() {
        for notice in [HUDNotice.textCopied, .micNotReady, .nothingHeard, .micFailed, .notTranscribed(nil), .cutOff(minutes: 10)] {
            XCTAssertNotNil(notice.title)
            XCTAssertFalse(notice.text.isEmpty)
            XCTAssertGreaterThan(notice.duration, HUDNotice(text: "Copied", symbol: "").duration)
        }
        XCTAssertEqual(HUDNotice.textCopied.text, "It’s copied. Press ⌘V")
        XCTAssertEqual(HUDNotice.notTranscribed("The key was refused.").text, "The key was refused.")
    }

    /// Only when nobody spoke: a text OLIV refused needs no step closer.
    func testNoVoiceIsSaidOnlyWhenThereWasNone() {
        func heardNobody(_ reason: String, seconds: Double = 2) -> Bool {
            DictationController.heardNobody(
                DictationResult(raw: "", final: "", tSTT: 0, tCleanup: 0, llmRan: false,
                                gateReason: reason, guardrailFlag: "", cleanupError: nil, noSpeech: true),
                samples: Int(seconds * AudioCapture.targetSampleRate))
        }
        XCTAssertTrue(heardNobody("silent"))
        XCTAssertTrue(heardNobody("noise"))
        XCTAssertFalse(heardNobody("silent", seconds: 1))
        for reason in ["hallucination", "too_long", "no_speech", ""] { XCTAssertFalse(heardNobody(reason), reason) }
    }
}

final class LaunchHistoryTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "oliv.tests.launch.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func launch(_ version: String = "0.3.0") -> LaunchHistory { LaunchHistory(defaults: defaults, version: version) }

    func testANewMacStaysNewUntilTheFirstRunIsDone() {
        XCTAssertEqual(launch().arrival, .fresh)
        // macOS restarted OLIV for Input Monitoring; the settings exist by now.
        defaults.set("control+shift+z", forKey: "oliv.undoHotkey")
        let second = launch()
        XCTAssertEqual(second.arrival, .started)
        second.finish()
        XCTAssertEqual(launch().arrival, .known)
        XCTAssertEqual(launch("0.3.1").arrival, .updated)
        XCTAssertEqual(launch("0.3.1").arrival, .known)
    }

    @MainActor
    func testTheOldAppIsRecognised() {
        // What 0.2.2 leaves behind after one launch.
        _ = OLIVSettings(defaults: defaults, keychain: InMemoryKeychain())
        XCTAssertEqual(launch().arrival, .fromOldApp)
        // Quit in the middle of the download: still someone from the old app.
        let second = launch()
        XCTAssertEqual(second.arrival, .fromOldApp)
        second.finish()
        XCTAssertEqual(launch().arrival, .known)
    }

    func testTheWindowOpensUnlessTheMacStartedOLIVAndAllIsWell() {
        XCTAssertTrue(LaunchHistory.opensWindow(arrival: .known, atLogin: false, works: true))
        XCTAssertFalse(LaunchHistory.opensWindow(arrival: .known, atLogin: true, works: true))
        XCTAssertTrue(LaunchHistory.opensWindow(arrival: .updated, atLogin: true, works: true))
        XCTAssertTrue(LaunchHistory.opensWindow(arrival: .known, atLogin: true, works: false))
    }
}

@MainActor
final class FirstRunTests: XCTestCase {
    private typealias Step = FirstRunModel.Step

    func testWhoSeesWhichSteps() {
        let all: [Step] = [.permissions, .model, .firstSentence]
        func steps(_ arrival: Arrival, _ granted: Bool, _ ready: Bool) -> [Step] {
            FirstRunModel.steps(arrival: arrival, permissionsGranted: granted, placeReady: ready)
        }
        XCTAssertEqual(steps(.fresh, false, false), all)
        XCTAssertEqual(steps(.fresh, true, false), all)
        XCTAssertEqual(steps(.fresh, true, true), [], "permissions and a model: nothing to set up")
        XCTAssertEqual(steps(.started, true, true), all, "restarted by macOS on the way: the sentence is still to come")
        XCTAssertEqual(steps(.fromOldApp, true, false), [.model])
        XCTAssertEqual(steps(.fromOldApp, false, true), [.permissions])
        XCTAssertEqual(steps(.fromOldApp, false, false), [.permissions, .model])
        XCTAssertEqual(steps(.fromOldApp, true, true), [])
        for arrival in [Arrival.updated, .known] { XCTAssertEqual(steps(arrival, false, false), []) }
    }

    private func model(_ arrival: Arrival, granted: Bool = false, place: DictationPlace = .thisMac, ready: Bool = false,
                       serverSet: Bool = false, onFinish: @escaping () -> Void = {}) -> FirstRunModel {
        FirstRunModel(arrival: arrival, permissionsGranted: granted, place: place, modelReady: ready,
                      serverSet: serverSet, onFinish: onFinish)
    }

    func testOneStepAtATimeAndTheNumbersStay() {
        let run = model(.fresh)
        XCTAssertEqual(run.current(permissionsGranted: false, place: .thisMac, modelReady: false), .permissions)
        XCTAssertEqual(run.counter(.permissions), "1 of 3")
        XCTAssertEqual(run.current(permissionsGranted: true, place: .thisMac, modelReady: false), .model)
        XCTAssertEqual(run.counter(.model), "2 of 3")
        XCTAssertEqual(run.current(permissionsGranted: true, place: .thisMac, modelReady: true), .firstSentence)
        XCTAssertEqual(run.counter(.firstSentence), "3 of 3")
        // A permission taken away again on the way comes first again.
        XCTAssertEqual(run.current(permissionsGranted: false, place: .thisMac, modelReady: true), .permissions)
    }

    func testAServerNeedsToBeConfirmed() {
        let run = model(.fresh, granted: true)
        // Valid after the first letters of an address: not yet the user's word.
        XCTAssertEqual(run.current(permissionsGranted: true, place: .server, modelReady: false), .model)
        run.choosesServer = true
        run.confirmServer()
        XCTAssertFalse(run.choosesServer)
        XCTAssertEqual(run.current(permissionsGranted: true, place: .server, modelReady: false), .firstSentence)
        // Back to this Mac: the download is needed after all.
        XCTAssertEqual(run.current(permissionsGranted: true, place: .thisMac, modelReady: false), .model)
    }

    func testTheLastStepWaitsForSpeechNotForTyping() {
        let run = model(.fresh, granted: true)
        run.beginSentence(dictations: 4)
        run.sentence = "typed by hand"
        XCTAssertFalse(run.hasSpoken(dictations: 4))
        run.dictationEnded(dictations: 4)
        XCTAssertEqual(run.emptyTries, 1)
        run.beginSentence(dictations: 5)   // the page was left and opened again
        XCTAssertTrue(run.hasSpoken(dictations: 5))
        run.dictationEnded(dictations: 5)
        XCTAssertEqual(run.emptyTries, 1)
    }

    /// "Say your first sentence" would be a trap while none can arrive.
    func testTheLastStepSaysWhyNoSentenceCanArrive() {
        XCTAssertEqual(FirstRunModel.obstacle(.cannotStart, spoken: false), .cannotStart)
        XCTAssertEqual(FirstRunModel.obstacle(.paused, spoken: false), .paused)
        XCTAssertNil(FirstRunModel.obstacle(.ready, spoken: false))
        XCTAssertNil(FirstRunModel.obstacle(.paused, spoken: true), "the sentence is there: only the button is left")
        // Its button does one of two things.
        XCTAssertEqual(HomeState.cannotStart.action(total: 0)?.action, .startAgain)
        XCTAssertEqual(HomeState.paused.action(total: 0)?.action, .listen)
    }

    func testOnlyTheMissingStepForTheOldApp() {
        var finished = 0
        let run = model(.fromOldApp, granted: true) { finished += 1 }
        XCTAssertTrue(run.isActive)
        XCTAssertTrue(run.showsWhatChanged)
        XCTAssertNil(run.counter(.model), "one step is not “1 of 1”")
        XCTAssertNil(run.current(permissionsGranted: true, place: .thisMac, modelReady: true))
        run.finish()
        run.finish()
        XCTAssertFalse(run.isActive)
        XCTAssertEqual(finished, 1)
    }

    /// "You're all set!" stands on Home once, and only for who came that way.
    func testTheFarewellIsSaidOnce() {
        let run = model(.fresh, granted: true)
        XCTAssertFalse(run.justFinished)
        run.finish()
        XCTAssertTrue(run.justFinished)
        run.endFarewell()
        XCTAssertFalse(run.justFinished)
        let old = model(.fromOldApp, granted: true)
        old.finish()
        XCTAssertFalse(old.justFinished, "who knows OLIV needs no word on where it went")
    }

    func testAnOldAppWithAServerSeesOneLineOnly() {
        var finished = 0
        let run = model(.fromOldApp, granted: true, place: .server, serverSet: true) { finished += 1 }
        XCTAssertFalse(run.isActive)
        XCTAssertEqual(finished, 1)
        XCTAssertTrue(run.showsWhatChanged)
        XCTAssertFalse(WhatChangedNote.text(.server).contains("X1"), "their server may run something else")
        run.dismissWhatChanged()
        XCTAssertFalse(run.showsWhatChanged)
    }
}

@MainActor
final class MainWindowTests: XCTestCase {
    private func controller(_ policies: @escaping (NSApplication.ActivationPolicy) -> Void = { _ in },
                            presented: @escaping (NSWindow) -> Void = { _ in },
                            onClose: @escaping () -> Void = {}) -> MainWindowController {
        MainWindowController(frameName: nil, present: presented, setPolicy: policies, onClose: onClose) {
            AnyView(Text(verbatim: "page"))
        }
    }

    // Closing must RELEASE the window: a retained NSHostingController keeps
    // the views alive, and their 1 s permission poll would keep firing forever
    // behind a closed window. show() after close builds it anew.
    func testCloseReleasesTheWindowAndShowBuildsANewOne() throws {
        var closed = 0
        let controller = controller(onClose: { closed += 1 })
        controller.show()
        let first = try XCTUnwrap(controller.window)
        controller.show()
        XCTAssertIdentical(controller.window, first, "one window, however often it is asked for")
        first.close()
        XCTAssertNil(controller.window)
        XCTAssertEqual(closed, 1)
        controller.show()
        XCTAssertNotIdentical(try XCTUnwrap(controller.window), first)
        controller.window?.close()
    }

    func testDockIconOnlyWhileTheWindowIsOpen() {
        var policies: [NSApplication.ActivationPolicy] = []
        var presented = 0
        let controller = controller({ policies.append($0) }, presented: { _ in presented += 1 })
        controller.show()
        XCTAssertEqual(policies, [.regular])
        XCTAssertEqual(presented, 1)
        controller.window?.close()
        XCTAssertEqual(policies, [.regular, .accessory])
    }

    func testTheWindowCanBeUsedFromTheKeyboardAndResized() throws {
        let controller = controller()
        controller.show()
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.styleMask.isSuperset(of: [.closable, .miniaturizable, .resizable]))
        XCTAssertEqual(window.contentMinSize, MainWindowController.minimumSize)
        XCTAssertEqual(window.title, "OLIV", "named in the Dock and Mission Control though the title bar is empty")
        XCTAssertEqual(MainPage.allCases.map { String($0.shortcut.character) }, ["1", "2", "3", "4"])
        window.close()
    }

    func testTextSizesStepAndStop() {
        XCTAssertEqual(TextScale.next(after: 1), 1.15)
        XCTAssertEqual(TextScale.next(after: 1.5), 1.5)
        XCTAssertEqual(TextScale.previous(before: 1.3), 1.15)
        XCTAssertEqual(TextScale.previous(before: 1), 1)
    }

    /// The pill says why, before anything is recorded.
    func testAPressThatCanNotWorkDoesNotRecord() {
        let state = AppState()
        let controller = DictationController(appState: state)
        var asked = 0
        controller.pressBlocked = {
            asked += 1
            return HomeState.model(.missing).pressNotice(total: 1)
        }
        controller.handlePress()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(state.status, .idle)
        // Paused: OLIV does nothing at all, not even complain.
        state.dictationEnabled = false
        controller.handlePress()
        XCTAssertEqual(asked, 1)
    }

    func testDictationsAreCountedWithoutHistory() {
        let state = AppState()
        XCTAssertEqual(state.dictationCount, 0)
        state.lastDictation = LastDictationStats(chars: 3, sttSeconds: 1, cleanupSeconds: 0)
        XCTAssertEqual(state.dictationCount, 1)
        XCTAssertTrue(state.transcripts.entries.isEmpty)
    }
}
