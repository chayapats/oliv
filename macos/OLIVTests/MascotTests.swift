// The olive moves only when something has just happened, and an open window
// costs nothing. Windows are built but never shown on screen.

import AppKit
import SwiftUI
import XCTest
@testable import OLIV

@MainActor
final class MascotTests: XCTestCase {
    func testEveryMoodAndEveryStepOfTheWaveHasAPicture() {
        let steps = (1...11).map { String(format: "MascotWave%02d", $0) } + (0...11).map { String(format: "MascotDownload%02d", $0) }
        let sizes = (Mascot.Mood.allCases.map(\.rawValue) + steps).map { name -> NSSize? in
            let image = NSImage(named: name)
            XCTAssertNotNil(image, name)
            return image?.size
        }
        XCTAssertEqual(Set(sizes.map { $0.map(NSStringFromSize) }).count, 1, "one canvas, or the olive jumps between pictures")
    }

    /// What `view` looks like every 0.1 s, for three seconds. Things move here
    /// whatever this Mac's own "Reduce motion" says (GitHub's has it on); a test
    /// of stillness sets it on its view.
    static func pictures(_ view: some View, size: NSSize = NSSize(width: 120, height: 120), count: Int = 30) throws -> [Data] {
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(.white)
            .environment(\._accessibilityReduceMotion, false))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        return try (0..<count).map { _ in
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            hosting.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
    }

    func testItWavesOnceAndIsStillAgain() throws {
        let still = try XCTUnwrap(Self.pictures(Mascot(mood: .wave)).last)
        let waving = try Self.pictures(Mascot(mood: .wave, greets: true))
        XCTAssertGreaterThan(Set(waving).count, 6)
        XCTAssertEqual(Set(waving.suffix(5)), [still], "over within two and a half seconds")
        // Nothing to wave at while OLIV can't work.
        XCTAssertEqual(Set(try Self.pictures(Mascot(mood: .shock, greets: true))).count, 1)
    }

    func testNothingMovesWithReduceMotion() throws {
        XCTAssertEqual(Set(try Self.pictures(Mascot(mood: .wave, greets: true, cheers: true)
            .environment(\._accessibilityReduceMotion, true))).count, 1)
        XCTAssertEqual(Set(try Self.pictures(Mascot(mood: .love, cheers: true).environment(\.stillPictures, true))).count, 1)
        // Nor while the window is behind others.
        XCTAssertEqual(Set(try Self.pictures(Mascot(mood: .wave, greets: true).environment(\.windowShows, false))).count, 1)
    }

    /// The names in the sidebar beside their symbols, at every size of the text.
    func testPageNamesFitOnOneLine() {
        for scale in TextScale.steps {
            // Less the paddings, the symbol, its gap and the count of suggestions.
            let room = MainWindowView.sidebarWidth(scale) - 2 * (8 + 9) - 18 * scale - 7 - (7 + 12 + 8 * scale)
            for page in MainPage.allCases {
                let font = NSFont.systemFont(ofSize: 13.5 * scale, weight: .semibold)
                let names = [AppLanguage.english, .thai].map { language in
                    switch page {
                    case .home: return language.text("Home")
                    case .words: return language.text("My words")
                    case .voice: return language.text("Voice commands")
                    case .settings: return language.text("Settings")
                    }
                }
                for name in names {
                    // Only My words has a count.
                    let free = page == .words ? room : room + 7 + 12 + 8 * scale
                    XCTAssertLessThanOrEqual(NSAttributedString(string: name, attributes: [.font: font]).size().width, free,
                                             "\(name) at \(scale)")
                }
            }
        }
    }
}

/// Measured, not asserted against a machine: how busy an open window keeps the
/// Mac. TEST_RUNNER_OLIV_IDLE_CPU=1 (seconds per window: 10).
@MainActor
final class IdleWindowTests: XCTestCase {
    private func processorSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Percent of one core over the next seconds.
    private func load(_ seconds: Double) -> Double {
        let time = Date(), before = processorSeconds()
        RunLoop.main.run(until: time.addingTimeInterval(seconds))
        return (processorSeconds() - before) / Date().timeIntervalSince(time) * 100
    }

    func testAnOpenWindowIsIdle() throws {
        guard ProcessInfo.processInfo.environment["OLIV_IDLE_CPU"] == "1" else { throw XCTSkip("set OLIV_IDLE_CPU=1") }
        let suite = "oliv.tests.idle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        var results: [(String, Double, Double)] = [("no window", load(2), load(10))]

        func window(_ name: String, arrival: String, page: MainPage = .home, model: ModelStoreState = .ready,
                    restless: Bool = false) {
            defaults.set(arrival, forKey: LaunchHistory.firstRunKey)
            let app = AppDelegate(launch: LaunchHistory(defaults: defaults, version: "0.3.0"),
                                  settings: OLIVSettings(defaults: defaults, keychain: InMemoryKeychain()),
                                  voiceEditSettings: VoiceEditSettings(defaults: defaults),
                                  permissions: PermissionsModel(microphone: .granted, inputMonitoring: .granted, accessibility: .granted),
                                  store: ModelStore(state: model))
            app.settings.onChange = nil
            app.voiceEditSettings.onChange = nil
            app.controller.sidecar?.onCannotStart = nil
            app.appState.recordTranscript("พรุ่งนี้ sync กันก่อน meeting", date: Date())
            app.appState.requestedPage = page
            let controller = MainWindowController(frameName: nil, present: { _ in }, setPolicy: { _ in }) {
                AnyView(app.mainWindowContent(checkServer: { _ in true }).defaultAppStorage(defaults)
                    .overlay(alignment: .bottomTrailing) { if restless { Restless() } })
            }
            controller.show()
            let opening = load(3)   // the wave is in here
            results.append((name, opening, load(10)))
            controller.window?.close()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
        }
        window("Home, ready", arrival: "done")
        window("first run, first sentence", arrival: "new")
        window("My words", arrival: "done", page: .words)
        window("Voice commands", arrival: "done", page: .voice)
        window("Settings", arrival: "done", page: .settings)
        // The same window with a picture that never rests: the measure sees it.
        window("Home with an endless animation", arrival: "done", restless: true)
        for (name, opening, idle) in results {
            print(String(format: "IDLE %@: first seconds %.1f %%, then %.2f %% of one core", name, opening, idle))
        }
        let restless = try XCTUnwrap(results.last?.2)
        for (name, _, idle) in results.dropLast() { XCTAssertLessThan(idle, restless / 3, name) }
    }

    /// The download page while bytes arrive, reported as often as the download
    /// does it, beside the same page when nobody can see it.
    func testADownloadIsCheapToWatch() throws {
        guard ProcessInfo.processInfo.environment["OLIV_IDLE_CPU"] == "1" else { throw XCTSkip("set OLIV_IDLE_CPU=1") }
        struct Page: View {
            let rate: Int64
            @State private var received: Int64 = 400_000_000
            private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
            var body: some View {
                DownloadScene(.downloading(received: received, total: 4_003_594_557), total: 4_003_594_557, minutesLeft: 4)
                    .frame(width: 400).frame(width: 604, height: 532)
                    .onReceive(clock) { _ in received += rate / 2 }
            }
        }
        func measure(_ name: String, _ rate: Int64, shows: Bool = true) {
            let controller = MainWindowController(frameName: nil, present: { _ in }, setPolicy: { _ in }) {
                AnyView(Page(rate: rate).environment(\.windowShows, shows))
            }
            controller.show()
            _ = load(3)
            print(String(format: "IDLE download %@: %.2f %% of one core", name, load(20)))
            controller.window?.contentViewController = nil
            controller.window?.close()
        }
        autoreleasepool { measure("50 MB/s", 50_000_000) }
        autoreleasepool { measure("10 MB/s", 10_000_000) }
        autoreleasepool { measure("10 MB/s, not visible", 10_000_000, shows: false) }
        print(String(format: "IDLE download over: %.2f %% of one core", load(5)))
    }

    /// The olive waving for ever, which it must not do.
    private struct Restless: View {
        @State private var frame = 1
        var body: some View {
            Image(String(format: "MascotWave%02d", frame)).resizable().frame(width: 95, height: 100)
                .task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(80))
                        frame = frame % 11 + 1
                    }
                }
        }
    }
}
