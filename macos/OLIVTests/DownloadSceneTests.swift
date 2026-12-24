// The download page: honest about the time, and quiet when nobody looks.

import AppKit
import SwiftUI
import XCTest
@testable import OLIV

final class DownloadPaceTests: XCTestCase {
    private static let total: Int64 = 4_000_000_000

    func testTheTimeLeftComesFromTheLastSeconds() {
        var pace = DownloadPace()
        XCTAssertNil(pace.minutesLeft(of: Self.total))
        for second in 0...2 { pace.add(Int64(second) * 10_000_000, at: Double(second)) }
        XCTAssertNil(pace.minutesLeft(of: Self.total), "too early to say")
        for second in 3...60 { pace.add(Int64(second) * 10_000_000, at: Double(second)) }
        // 3.4 GB at 10 MB a second are 340 s.
        XCTAssertEqual(pace.minutesLeft(of: Self.total), 6)
        // Ten times slower: seen after the window, not averaged over an hour.
        for second in 1...30 { pace.add(600_000_000 + Int64(second) * 1_000_000, at: 60 + Double(second)) }
        XCTAssertEqual(pace.minutesLeft(of: Self.total), 60, "3.37 GB at 1 MB a second, 56 min, to the next five")
    }

    func testAFileThatStartsAgainAndALineThatStandsStill() {
        var pace = DownloadPace()
        for second in 0...10 { pace.add(1_000_000_000 + Int64(second) * 10_000_000, at: Double(second)) }
        pace.add(500_000_000, at: 11)
        XCTAssertNil(pace.minutesLeft(of: Self.total))
        for second in 12...40 { pace.add(500_000_000, at: Double(second)) }
        XCTAssertNil(pace.minutesLeft(of: Self.total), "nothing arrives: no number is better than a wrong one")
    }

    func testTheWords() {
        XCTAssertEqual(DownloadPace.text(1), "Less than a minute left")
        XCTAssertEqual(DownloadPace.text(4), "About 4 min left")
        XCTAssertEqual(DownloadPace.text(75), "More than an hour left")
        XCTAssertEqual(DownloadPace.text(150), "More than 2 hours left")
    }
}

@MainActor
final class DownloadSceneTests: XCTestCase {
    private static let total: Int64 = 4_003_594_557
    private static let size = NSSize(width: 420, height: 260)

    private func scene(_ received: Int64) -> DownloadScene {
        DownloadScene(.downloading(received: received, total: Self.total), total: Self.total)!
    }

    func testOnlyADownloadHasAScene() {
        XCTAssertNotNil(DownloadScene(.downloading(received: 0, total: 0), total: 0), "before the first byte")
        XCTAssertNotNil(DownloadScene(.paused(received: 1, total: 2), total: 2))
        XCTAssertNotNil(DownloadScene(.verifying, total: 2))
        for state in [ModelStoreState.missing, .ready, .failed(.offline)] { XCTAssertNil(DownloadScene(state, total: 2)) }
    }

    func testTheLinesClaimNothingTheyShouldNot() {
        let lines = DownloadLine.all
        XCTAssertEqual(Set(lines).count, lines.count)
        for line in lines {
            for word in ["accura", "best", "perfect", "faster", "never wrong", "%"] {
                XCTAssertFalse(line.localizedCaseInsensitiveContains(word), line)
            }
        }
    }

    /// A download that grows by ten percent while it is looked at.
    private struct Growing: View {
        @State private var received: Int64 = 1_000_000_000
        var body: some View {
            DownloadScene(.downloading(received: received, total: DownloadSceneTests.total), total: DownloadSceneTests.total)
                .task {
                    try? await Task.sleep(for: .milliseconds(500))
                    received += 400_000_000
                }
        }
    }

    func testTheOliveWalksOnWhenMoreHasArrivedAndOnlyWhenItMay() throws {
        let walking = try MascotTests.pictures(Growing(), size: Self.size, count: 36)
        XCTAssertGreaterThan(Set(walking).count, 8)
        XCTAssertEqual(Set(walking.suffix(5)).count, 1, "two seconds, then it waits for more")
        // It still stands where the bar ends, but does not walk there.
        for still in [AnyView(Growing().environment(\._accessibilityReduceMotion, true)),
                      AnyView(Growing().environment(\.windowShows, false))] {
            XCTAssertEqual(Set(try MascotTests.pictures(still, size: Self.size)).count, 2, "before and after")
        }
    }

    func testThePartyEndsAndNobodyIsForcedToIt() throws {
        let party = try MascotTests.pictures(Party(parties: 1).frame(width: 300, height: 260), size: Self.size, count: 38)
        XCTAssertGreaterThan(Set(party).count, 10)
        let empty = try MascotTests.pictures(Party(parties: 0).frame(width: 300, height: 260), size: Self.size, count: 1)
        XCTAssertEqual(party.last, empty.first, "nothing is left")
        for quiet in [AnyView(Party(parties: 1).environment(\._accessibilityReduceMotion, true)),
                      AnyView(Party(parties: 1).environment(\.windowShows, false))] {
            XCTAssertEqual(Set(try MascotTests.pictures(quiet, size: Self.size, count: 10)), Set(empty))
        }
    }

    /// The window tells its pages when nobody can see it.
    func testAWindowNobodySeesSaysSo() {
        var seen: [Bool] = []
        struct Reader: View {
            @Environment(\.windowShows) var shows
            let note: (Bool) -> Void
            var body: some View { Color.clear.onChange(of: shows, initial: true) { note(shows) } }
        }
        let controller = MainWindowController(frameName: nil, present: { _ in }, setPolicy: { _ in }) {
            AnyView(Reader { seen.append($0) })
        }
        controller.show()
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(seen, [true])
        // Never put on the screen, so macOS says it can't be seen.
        controller.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(seen, [true, false])
        controller.window?.close()
    }
}
