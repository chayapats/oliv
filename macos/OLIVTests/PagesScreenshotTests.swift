// Offscreen pictures of the Words, Voice and Settings pages in every state, at
// the width the narrowest window leaves them. Nothing is shown on
// screen and no real settings, Keychain items or microphone are touched.
//
// Skipped unless OLIV_SCREENSHOT_DIR is set; language and appearance work as in
// InterfaceScreenshotTests:
//
//   TEST_RUNNER_OLIV_SCREENSHOT_DIR=/tmp/oliv-pages TEST_RUNNER_OLIV_SCREENSHOT_APPEARANCE=dark \
//   xcodebuild test … -testLanguage th -testRegion TH -only-testing:OLIVTests/PagesScreenshotTests

import AppKit
import SwiftUI
import XCTest
@testable import OLIV

/// Windows of the picture tests are never on screen; this has AppKit draw them
/// like the one in use, with switches in colour.
enum WindowInUse {
    private static var original: [(Method, IMP)] = []

    static func draw() {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["_hasActiveAppearance", "hasKeyAppearance", "hasMainAppearance", "isKeyWindow", "isMainWindow"] {
            guard let method = class_getInstanceMethod(NSWindow.self, Selector((name))) else { continue }
            original.append((method, method_setImplementation(method, imp_implementationWithBlock(yes))))
        }
    }

    static func stop() {
        for (method, implementation) in original { method_setImplementation(method, implementation) }
        original = []
    }
}

@MainActor
final class PagesScreenshotTests: XCTestCase {
    /// The smallest window less its sidebar.
    private static let narrow = MainWindowController.minimumSize.width - MainWindowView.sidebarWidth(1)
    private static let wide: CGFloat = 820
    /// The smallest window with the largest text: its sidebar is wider too.
    private static let largest = MainWindowController.minimumSize.width - MainWindowView.sidebarWidth(TextScale.steps.last!)

    private var outputDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settings: OLIVSettings!
    private var voice: VoiceEditSettings!
    private var appState: AppState!
    /// For the buttons only; nothing in a picture is pressed.
    private var app: AppDelegate!

    override func setUpWithError() throws {
        guard let dir = ProcessInfo.processInfo.environment["OLIV_SCREENSHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("set OLIV_SCREENSHOT_DIR to render the pages")
        }
        WindowInUse.draw()
        outputDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        suiteName = "oliv.tests.pages.shots.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        settings = OLIVSettings(defaults: defaults, keychain: InMemoryKeychain())
        settings.place = .thisMac
        voice = VoiceEditSettings(defaults: defaults)
        appState = AppState()
        app = AppDelegate(launch: LaunchHistory(defaults: defaults, version: "0.3.0"), settings: settings, voiceEditSettings: voice,
                          permissions: PermissionsModel(microphone: .granted, inputMonitoring: .granted, accessibility: .granted),
                          store: ModelStore(state: .ready))
        settings.onChange = nil
        voice.onChange = nil
        app.controller.sidecar?.onCannotStart = nil
    }

    override func tearDownWithError() throws {
        WindowInUse.stop()
        if let suiteName { defaults?.removePersistentDomain(forName: suiteName) }
    }

    private var language: String { Bundle.main.preferredLocalizations.first ?? "en" }
    private var dark: Bool { ProcessInfo.processInfo.environment["OLIV_SCREENSHOT_APPEARANCE"] == "dark" }

    /// Draws the page as tall as its content, unless `height` is given.
    private func render<V: View>(_ page: V, _ name: String, width: CGFloat = narrow, height: CGFloat? = nil,
                                 models: ModelStore? = nil) throws {
        let scale = width == Self.largest ? TextScale.steps.last! : 1
        let root = page
            .environment(\.textScale, scale).environment(\.tightPage, width / scale < 420)
            .environmentObject(settings).environmentObject(voice).environmentObject(appState)
            .environmentObject(models ?? ModelStore(state: .ready)).environmentObject(app)
            .environment(\.stillPictures, true)
            .environment(\.locale, Locale(identifier: language)).environment(\.controlActiveState, .key)
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height ?? 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        func settle(_ height: CGFloat) {
            hosting.setFrameSize(CGSize(width: width, height: height))
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            hosting.layoutSubtreeIfNeeded()
        }
        settle(height ?? 700)
        if height == nil, let content = Self.scrollView(in: hosting)?.documentView?.frame.height {
            settle(max(320, content))
        }
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: outputDir.appendingPathComponent("\(language)-\(dark ? "dark-" : "")\(name).png"))
        window.contentView = nil
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    private func addWords() {
        settings.addDictionaryEntry(word: "คุณวรวิทย์", correction: nil)
        settings.addDictionaryEntry(word: "Kubernetes", correction: "คูเบอร์เนติส")
        settings.addDictionaryEntry(word: "บางแค", correction: "บางแก")
        settings.addDictionaryEntry(word: "ใบเสนอราคาฉบับแก้ไขครั้งที่สองของฝ่ายจัดซื้อ", correction: "ใบเสนอราคาฉบับแก้ไขครั้งที่ 2")
        settings.addDictionaryEntry(word: "Grafana", correction: "กราฟาน่า")
        settings.setDictionaryEntryStarred(id: settings.dictionaryEntries[0].id, starred: true)
        settings.setDictionaryEntryEnabled(id: settings.dictionaryEntries[2].id, enabled: false)
    }

    private func localSync() -> DictionarySync { DictionarySync(defaults: defaults, autoSync: false) }

    // MARK: Words

    func testWords() async throws {
        try render(WordsPageContent(sync: localSync()), "words-empty")
        addWords()
        try render(WordsPageContent(sync: localSync()), "words")
        try render(WordsPageContent(sync: localSync()), "words-wide", width: Self.wide, height: 640)
        try render(WordsPageContent(sync: localSync(), draft: WordDraft(word: "กาฟาน่า -> Grafana")), "words-arrow")
        try render(WordsPageContent(sync: localSync(), draft: WordDraft(word: "Graphana", heard: "กราฟาน่า", isCorrection: true)),
                   "words-correction")
        try render(WordsPageContent(sync: localSync(), draft: WordDraft(word: "บางแค")), "words-long",
                   height: 420)
        try render(WordsPageContent(sync: localSync(), editing: settings.dictionaryEntries[4]), "words-editing")
        try render(WordsPageContent(sync: localSync(), selection: [settings.dictionaryEntries[1].id, settings.dictionaryEntries[3].id]),
                   "words-selecting")
        try render(WordsPageContent(sync: localSync(), search: "Kafka"), "words-not-found")
        let gone = RemovedWords([settings.dictionaryEntries[4].id], from: settings.dictionaryEntries)
        try render(WordsPageContent(sync: localSync(), removed: .words(gone),
                                    message: WordsPageContent.importCSV(Data("word,correction\nKafka,\nGrafana,กราฟาน่า\n".utf8),
                                                                        into: settings)), "words-undo-and-import")

        settings.proposeAutoLearnCandidates([
            AutoLearnCandidate(word: "Figma", correction: "ฟิกม่า", reason: AutoLearnCandidate.reasonUndoRedictate),
            AutoLearnCandidate(word: "Grafana", correction: "กราฟาน่าร์", reason: AutoLearnCandidate.reasonAddWord),
        ], explicit: true)
        settings.legacySnippets = ["ที่อยู่บริษัท": "99/9 อาคารตัวอย่าง ชั้น 9 ถนนตัวอย่าง แขวงตัวอย่าง เขตตัวอย่าง กรุงเทพฯ 10000"]
        settings.dictionaryAutoLearn = true
        settings.historyEnabled = false
        try render(WordsPageContent(sync: localSync()), "words-suggestions-and-older")
    }

    func testWordsWithAServerThatFails() async throws {
        addWords()
        settings.olivAPIURL = "https://oliv.example.com"
        settings.olivAPIKey = "oliv-test-key"
        settings.olivAPIEnabled = true
        let server = FakeDictionaryServer()
        server.failure = OLIVAPIError.http(403)
        let sync = DictionarySync(defaults: defaults, autoSync: false, makeRemote: { _ in server })
        sync.attach(to: settings)
        await sync.syncNow()
        try render(WordsPageContent(sync: sync), "words-server-failed", height: 480)
        server.failure = nil
        server.limit = 3
        await sync.syncNow()
        try render(WordsPageContent(sync: sync), "words-server-full", height: 480)
    }

    /// Every page as someone sees it who needs the largest text on a small screen.
    func testLargestTextInTheSmallestWindow() throws {
        try render(WordsPageContent(sync: localSync()), "largest-words-empty", width: Self.largest)
        addWords()
        try render(WordsPageContent(sync: localSync(), draft: WordDraft(word: "Graphana", heard: "กราฟาน่า", isCorrection: true)),
                   "largest-words-correction", width: Self.largest)
        try render(WordsPageContent(sync: localSync(), editing: settings.dictionaryEntries[4]), "largest-words-editing",
                   width: Self.largest)
        try render(WordsPageContent(sync: localSync(), selection: [settings.dictionaryEntries[1].id]),
                   "largest-words-selecting", width: Self.largest)
        settings.proposeAutoLearnCandidates(
            [AutoLearnCandidate(word: "Figma", correction: "ฟิกม่า", reason: AutoLearnCandidate.reasonUndoRedictate)], explicit: true)
        try render(WordsPageContent(sync: localSync()), "largest-words-suggestion", width: Self.largest)
        voice.commandEnabled = true
        voice.setTranslation(true, in: settings)
        settings.formatCommands = true
        try render(VoicePage(), "largest-voice", width: Self.largest)
        settings.addVerbatimApp("com.apple.Terminal")
        try render(SettingsMainPage(showsAdvanced: true), "largest-settings-advanced", width: Self.largest)
        settings.useServer(url: "https://oliv.example.com", key: "synthetic-key")
        try render(SettingsMainPage(), "largest-settings-server", width: Self.largest)
    }

    // MARK: Voice

    func testVoice() throws {
        try render(VoicePage(), "voice-off")
        voice.setTranslation(true, in: settings)
        settings.formatCommands = true
        try render(VoicePage(), "voice-on")
        try render(VoicePage(), "voice-on-wide", width: Self.wide)
        settings.hotkeySecondaryID = HotkeyChord(keys: [.rightOption, .rightCommand]).id
        try render(VoicePage(), "voice-keys-clash")
        settings.hotkeySecondaryID = ""
        try render(VoicePage(), "voice-no-second-key")
    }

    func testVoiceWithoutTheModelAndOnAServer() throws {
        let states: [(String, ModelStoreState)] = [
            ("missing", .missing), ("downloading", .downloading(received: 2_310_000_000, total: 4_003_594_557)),
            ("offline", .failed(.offline)),
        ]
        for (name, state) in states {
            try render(VoicePage(), "voice-model-\(name)", height: 360, models: ModelStore(state: state))
        }
        settings.place = .server
        try render(VoicePage(), "voice-server", height: 360)
    }

    // MARK: Settings

    func testSettings() throws {
        try render(SettingsMainPage(), "settings")
        try render(SettingsMainPage(), "settings-wide", width: Self.wide)
        settings.addVerbatimApp("com.apple.Terminal")
        voice.addTranslationApp("com.apple.mail")
        settings.addVerbatimApp("com.example.not-installed")
        voice.setTranslation(true, in: settings)
        settings.showRecordingIndicator = false
        settings.cleanupEnabled = false
        try render(SettingsMainPage(), "settings-changed")
        settings.hotkeyID = HotkeyKey.regularKey(keyCode: 0x03, characters: "f").id
        settings.micDevice = "a-microphone-that-is-gone"
        settings.place = .server
        try render(SettingsMainPage(), "settings-warnings", height: 900)
    }

    func testAdvanced() throws {
        let page = SettingsMainPage(showsAdvanced: true)
        try render(page, "advanced")
        settings.undoHotkeyID = settings.hotkeyID
        settings.cleanupMemoryMode = .responsive
        settings.polisherTier = .x1Pro
        settings.echoCancellation = false
        settings.cleanupEnabled = false
        try render(page, "advanced-large-and-clash", models: ModelStore(state: .ready, largeModelAvailable: true))
        try render(SettingsPane { ModelFilesCard() }, "advanced-old-models", height: 320,
                   models: ModelStore(state: .ready, oldModelsBytes: 6_480_000_000))
        let states: [(String, ModelStoreState)] = [
            ("missing", .missing), ("downloading", .downloading(received: 2_310_000_000, total: 4_003_594_557)),
            ("paused", .paused(received: 2_310_000_000, total: 4_003_594_557)), ("verifying", .verifying),
            ("offline", .failed(.offline)), ("server", .failed(.server(503))),
            ("space", .failed(.notEnoughSpace(needed: 5_000_000_000, free: 1_200_000_000))),
            ("damaged", .failed(.damaged)), ("cannot-write", .failed(.cannotWrite)),
        ]
        for (name, state) in states {
            try render(SettingsPane { ModelFilesCard() }, "advanced-model-\(name)", height: 320, models: ModelStore(state: state))
        }
    }
}
