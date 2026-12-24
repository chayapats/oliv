// Offscreen pictures of the "Where OLIV X1 runs" card in each of its states,
// for checking the wording and the Thai. Nothing shows on screen, and no real
// settings, Keychain items or servers are touched. Skipped unless
// OLIV_SCREENSHOT_DIR is set (see InterfaceScreenshotTests).

import AppKit
import SwiftUI
import XCTest
@testable import OLIV

@MainActor
final class ServerScreenshotTests: XCTestCase {
    private var directory: URL!
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["OLIV_SCREENSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("set OLIV_SCREENSHOT_DIR to render the server card")
        }
        WindowInUse.draw()
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suite = "oliv.tests.server-shots.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDownWithError() throws {
        WindowInUse.stop()
        if let suite { defaults?.removePersistentDomain(forName: suite) }
    }

    private func render<V: View>(_ view: V, name: String, width: CGFloat = 640) throws {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let dark = ProcessInfo.processInfo.environment["OLIV_SCREENSHOT_APPEARANCE"] == "dark"
        let root = view.padding(20).frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(SettingsStyle.canvas)
            .environment(\.locale, Locale(identifier: language))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 1200)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hosting.frame.size = hosting.fittingSize
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let picture = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: picture)
        let png = try XCTUnwrap(picture.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(language)\(dark ? "-dark" : "")-\(name).png"))
        window.contentView = nil
    }

    private func settings(server: Bool) -> OLIVSettings {
        let settings = OLIVSettings(defaults: defaults, keychain: InMemoryKeychain())
        if server { settings.useServer(url: "https://oliv.example.com", key: "synthetic-key") } else { settings.forgetServer() }
        return settings
    }

    func testCard() throws {
        try render(ServerSettingsView(), "1-this-mac", settings(server: false))
        for (name, state) in [
            ("2-server-empty", ServerForm.State.idle),
            ("3-testing", .testing),
            ("4-key-refused", .failed(ServerProblem(OLIVAPIError.http(401)))),
            ("5-nothing-running", .failed(ServerProblem(OLIVAPIError.refused))),
            ("6-local-network", .failed(ServerProblem(OLIVAPIError.localNetwork))),
        ] {
            let settings = settings(server: false)
            let form = ServerForm(state: state, typed: name == "2-server-empty" ? ("", "") : ("https://oliv.example.com", "synthetic-key"))
            try render(ServerSettingsView(form: form), name, settings)
        }
        for (name, state) in [
            ("7-in-use", ServerForm.State.idle),
            ("8-passed", .passed(ServerReport(host: "oliv.example.com"))),
            ("9-passed-old-server", .passed(ServerReport(host: "oliv.example.com", keyChecked: false))),
        ] {
            try render(ServerSettingsView(form: ServerForm(state: state)), name, settings(server: true))
        }
    }

    private func render(_ view: ServerSettingsView, _ name: String, _ settings: OLIVSettings) throws {
        try render(view.environmentObject(settings), name: name)
    }

    /// The model is on this Mac too, and recordings are waiting.
    func testKeptRecordings() throws {
        let kept = KeptRecordings()
        for _ in 0..<2 {
            kept.keep(KeptRecording(samples: [0], mode: .dictate, cleanup: true, staysOnThisMac: false))
        }
        try render(ServerSettingsView(link: ServerLink(defaults: defaults), kept: kept, model: ModelStore(state: .ready)),
                   "10-recordings-kept", settings(server: true))
    }

    /// The recording pill holds two lines: every sentence has to fit.
    func testNotices() throws {
        let model = HUDModel()
        model.phase = .notice
        model.notice = HUDNotice(text: String(localized: "Typing English needs OLIV X1 on this Mac. Typed what you said."),
                                 symbol: "exclamationmark.triangle.fill")
        try render(RecordingHUDView(model: model), name: "pill-translate-model", width: HUDLayout.canvas.width + 40)
        let briefs = Set([OLIVAPIError.offline, .refused, .timeout, .http(401), .http(429), .notSetUp, .http(500), .http(503)].map(\.brief)
                         + [DictationController.brief(nil)])
        for (index, brief) in briefs.sorted().enumerated() {
            for (name, notice) in [
                ("kept", HUDNotice.notTranscribed(String(localized: "\(brief) Kept: OLIV menu › Try Again"))),
                ("this-mac", HUDNotice(text: String(localized: "\(brief) This Mac did it instead."), symbol: "desktopcomputer")),
            ] {
                model.notice = notice
                try render(RecordingHUDView(model: model), name: "pill-\(name)-\(index)", width: HUDLayout.canvas.width + 40)
            }
        }
    }
}
