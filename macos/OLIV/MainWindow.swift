// The one OLIV window: a sidebar (Home, My words, Voice commands, Settings) and
// the page beside it. The first run happens on Home, in the same window.
//
// AppKit owns the window because a menu-bar app has to open it by itself: at
// launch, after an update, and when the app is opened a second time. Closing it
// frees the views, so nothing in them keeps asking for permissions or drawing.
//
// Dock icon: only while the window is open. OLIV lives in the menu bar and a
// Dock icon that is always there would be noise. But an open window without one
// is missing from the Dock, ⌘Tab and Mission Control's app list, and gets lost
// behind other apps, just when the first run sends people to System Settings
// and they have to find their way back.

import AppKit
import SwiftUI

// MARK: - The window

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 780, height: 560)
    /// Everything still fits, or scrolls, in Thai and at the largest text size.
    static let minimumSize = NSSize(width: 680, height: 480)

    private(set) var window: NSWindow?
    private let makeContent: () -> AnyView
    private let frameName: String?
    private let present: @MainActor (NSWindow) -> Void
    private let setPolicy: @MainActor (NSApplication.ActivationPolicy) -> Void
    private let onClose: () -> Void

    /// `present` and `setPolicy` are replaced in tests, which never put a
    /// window on the screen. `frameName` nil leaves the size unsaved.
    init(frameName: String? = "OLIVMainWindow",
         present: @escaping @MainActor (NSWindow) -> Void = { window in
             NSApp.activate(ignoringOtherApps: true)
             window.makeKeyAndOrderFront(nil)
         },
         setPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Void = { NSApp.setActivationPolicy($0) },
         onClose: @escaping () -> Void = {},
         content: @escaping () -> AnyView) {
        self.frameName = frameName
        self.present = present
        self.setPolicy = setPolicy
        self.onClose = onClose
        makeContent = content
        super.init()
    }

    var isOpen: Bool { window != nil }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        // First: an app without a Dock icon can't take the menu bar.
        setPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        present(window)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: Watched(sight: sight, content: makeContent()))
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = "OLIV"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        window.contentMinSize = Self.minimumSize
        window.setContentSize(Self.defaultSize)
        window.backgroundColor = NSColor(SettingsStyle.canvas)
        window.center()
        if let frameName {
            window.setFrameUsingName(frameName)
            window.setFrameAutosaveName(frameName)
        }
        window.delegate = self
        return window
    }

    private let sight = Sight()

    /// Whether anything of the window can be seen.
    @MainActor final class Sight: ObservableObject { @Published var shows = true }

    private struct Watched: View {
        @ObservedObject var sight: Sight
        let content: AnyView
        var body: some View { content.environment(\.windowShows, sight.shows) }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        let shows = window.occlusionState.contains(.visible)
        if shows != sight.shows { sight.shows = shows }
    }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window = nil
        sight.shows = true
        setPolicy(.accessory)
        onClose()
    }
}

extension AppDelegate {
    /// The page's environment: everything a page may ask for.
    func mainWindowContent(checkServer: @escaping ServerPing = ServerReach.answers,
                           fixing: FixingModel? = nil) -> AnyView {
        AnyView(
            MainWindowView(firstRun: firstRun, fixing: fixing ?? FixingModel(), checkServer: checkServer)
                .environmentObject(self)
                .environmentObject(appState)
                .environmentObject(settings)
                .environmentObject(voiceEditSettings)
                .environmentObject(store)
                .environmentObject(permissions)
                .environmentObject(dictionarySync)
        )
    }

    /// Open the window, or bring it forward, at `page`.
    /// Without a page: Home, or whatever an open window shows, with what is
    /// half typed in it.
    func showMainWindow(_ page: MainPage? = nil) {
        if let page = page ?? (mainWindow.isOpen ? nil : .home) { appState.requestedPage = page }
        refreshReadiness()
        mainWindow.show()
    }
}

// MARK: - Look

/// Colours of the window that the settings cards don't have.
enum WindowStyle {
    static let sidebar = color(0xECEEE7, 0x171815)
    static let selected = color(0xE0E8CE, 0x343D24)
    static let ink = color(0x23261C, 0xECEEE6)
    static let dim = color(0x5F6456, 0xA5AA9A)
    static let line = color(0xE3E6DC, 0x31332D)
    static let field = color(0xFFFFFF, 0x262823)
    /// A drawing of something of macOS, and what the olive says.
    static let paper = color(0xFFFFFF, 0x43473C)
    static let fieldBorder = color(0xA9BD7C, 0x65763F)
    static let keyBorder = color(0xC9CDBF, 0x4B4E44)
    static let track = color(0xDFE4D2, 0x383B32)
    /// White text sits on it in both appearances.
    static let button = color(0x526E29, 0x5B7A2E)
    static let warning = color(0x9A5B12, 0xE5A65B)

    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Text size, chosen with ⌘+ and ⌘−. macOS does not scale an app's text for it.
enum TextScale {
    static let key = "oliv.textScale"
    static let steps: [Double] = [1, 1.15, 1.3, 1.5]

    static func next(after scale: Double) -> Double { steps.first { $0 > scale + 0.01 } ?? steps.last! }
    static func previous(before scale: Double) -> Double { steps.last { $0 < scale - 0.01 } ?? steps.first! }
}

private struct TextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }

extension EnvironmentValues {
    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

private struct TextSize: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    @Environment(\.textScale) private var scale

    func body(content: Content) -> some View { content.font(.system(size: size * scale, weight: weight)) }
}

extension View {
    /// The system font at `size`, larger when the user asked for larger text.
    func textSize(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(TextSize(size: size, weight: weight))
    }
}

/// The one button that matters on a page.
struct MainButtonStyle: ButtonStyle {
    var wide = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.textScale) private var scale

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textSize(13.5, .semibold)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 8 * scale)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(WindowStyle.button.opacity(configuration.isPressed ? 0.8 : 1),
                        in: Capsule())
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

/// A small action written as text ("Copy", "Fix a word").
struct TextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textSize(12.5, .semibold)
            .foregroundStyle(SettingsStyle.accent)
            .lineLimit(1)
            .opacity(configuration.isPressed ? 0.6 : 1)
            // A finger's worth of room around small words.
            .padding(.vertical, 5)
            .contentShape(Rectangle())
    }
}

/// How much of the download is here.
struct DownloadBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(WindowStyle.track)
                .overlay(alignment: .leading) {
                    Capsule().fill(WindowStyle.button)
                        .frame(width: max(8, geo.size.width * min(1, max(0, fraction))))
                }
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("Download")
        .accessibilityValue(Text(verbatim: "\(Int(min(1, max(0, fraction)) * 100))%"))
    }
}

// MARK: - Sidebar and page

extension MainPage {
    var title: String {
        switch self {
        case .home: return String(localized: "Home")
        case .words: return String(localized: "My words")
        case .voice: return String(localized: "Voice commands")
        case .settings: return String(localized: "Settings")
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .words: return "character.book.closed"
        case .voice: return "waveform"
        case .settings: return "gearshape"
        }
    }

    /// ⌘1 to ⌘4.
    var shortcut: KeyEquivalent {
        KeyEquivalent(Character(String((Self.allCases.firstIndex(of: self) ?? 0) + 1)))
    }
}

struct MainWindowView: View {
    @ObservedObject var firstRun: FirstRunModel
    /// Kept here, so a look at another page does not lose a half-repaired text.
    @StateObject private var fixing: FixingModel
    let checkServer: ServerPing

    init(firstRun: FirstRunModel, fixing: @autoclosure @escaping () -> FixingModel, checkServer: @escaping ServerPing) {
        self.firstRun = firstRun
        _fixing = StateObject(wrappedValue: fixing())
        self.checkServer = checkServer
    }

    @EnvironmentObject private var coordinator: AppDelegate
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var permissions: PermissionsModel
    @EnvironmentObject private var store: ModelStore

    @State private var page: MainPage = .home
    @AppStorage(TextScale.key) private var textScale = 1.0
    @State private var contentWidth = MainWindowController.minimumSize.width
    /// The olive waves once per window, not at every visit to Home.
    @State private var greeted = false
    /// How often OLIV X1 has arrived while this window was open.
    @State private var parties = 0

    /// Only while the window is open: a permission given in System Settings
    /// shows here a moment later.
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.tightPage, contentWidth / textScale < 420)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                .background(SettingsStyle.canvas.ignoresSafeArea())
                .overlay { Party(parties: parties).ignoresSafeArea() }
        }
        .foregroundStyle(WindowStyle.ink)
        .tint(SettingsStyle.accent)
        .environment(\.textScale, textScale)
        .onReceive(poll) { _ in permissions.refresh() }
        .onChange(of: permissions.missing) { was, now in
            coordinator.refreshReadiness()
            // Back from System Settings by itself. Not after Input Monitoring:
            // macOS has a question of its own there, and OLIV opens again.
            if was.contains(.accessibility), !now.contains(.accessibility), !NSApp.isActive { coordinator.showMainWindow() }
        }
        .onChange(of: store.state) { was, now in
            guard now == .ready, page == .home else { return }
            switch was {
            case .downloading, .verifying: parties += 1
            default: break
            }
        }
        .onChange(of: appState.requestedPage, initial: true) { _, requested in
            guard let requested else { return }
            page = requested
            appState.requestedPage = nil
        }
        .onAppear {
            store.refresh()
            greeted = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
            store.refresh()
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .home:
            if firstRun.isActive {
                FirstRunView(model: firstRun, greets: !greeted)
            } else {
                HomePage(firstRun: firstRun, fixing: fixing, greets: !greeted, checkServer: checkServer) { page = $0 }
            }
        case .words: WordsPage()
        case .voice: VoicePage()
        case .settings: SettingsMainPage()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(MainPage.allCases) { item in
                SidebarItem(page: item, selected: page == item, count: item == .words ? settings.autoLearnCandidates.count : 0) {
                    page = item
                }
            }
            Spacer(minLength: 12)
            // The first step of the first run has a larger one.
            if !showsFirstStep { LanguageSwitch(page: page).padding(.leading, 5).padding(.bottom, 8) }
            footer
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 14)
        .frame(width: Self.sidebarWidth(textScale))
        .frame(maxHeight: .infinity)
        .background(WindowStyle.sidebar.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages")
    }

    private var showsFirstStep: Bool {
        page == .home && firstRun.isActive && firstRun.steps.first == firstRun.current(
            permissionsGranted: permissions.allGranted, place: settings.place, modelReady: store.isReady)
    }

    /// Every name on one line beside its symbol, at every text size.
    static func sidebarWidth(_ scale: Double) -> CGFloat { 176 + 112 * (scale - 1) }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: "OLIV X1")
            Text(verbatim: Self.soundLine(place: settings.place, host: settings.serverHost))
                .fixedSize(horizontal: false, vertical: true)
        }
        .textSize(12)
        .foregroundStyle(WindowStyle.dim)
        .padding(.horizontal, 9)
        .accessibilityElement(children: .combine)
    }

    /// Where the sound goes, in one line.
    static func soundLine(place: DictationPlace, host: String?) -> String {
        guard place == .server else { return String(localized: "Your voice stays on this Mac") }
        guard let host else { return String(localized: "No server yet") }
        return String(localized: "Your voice goes to \(host)", comment: "%@ is a server's host name")
    }
}

extension OLIVSettings {
    /// The server's name as people know it, without the scheme and path.
    var serverHost: String? {
        guard let host = URLComponents(string: olivAPIURL.trimmingCharacters(in: .whitespaces))?.host, !host.isEmpty else { return nil }
        return host
    }
}

private struct SidebarItem: View {
    let page: MainPage
    let selected: Bool
    /// Suggested words that wait for an answer.
    let count: Int
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.textScale) private var scale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: page.symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .textSize(13, .medium)
                    .foregroundStyle(selected ? SettingsStyle.accent : WindowStyle.dim)
                    .frame(width: 18 * scale)
                    .accessibilityHidden(true)
                Text(verbatim: page.title)
                    .textSize(13.5, selected ? .semibold : .regular)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .textSize(11, .semibold)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(SettingsStyle.accent.opacity(0.16), in: Capsule())
                        .foregroundStyle(SettingsStyle.accent)
                }
            }
            .foregroundStyle(selected ? SettingsStyle.accent : WindowStyle.ink)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(selected ? WindowStyle.selected : hovered ? WindowStyle.selected.opacity(0.45) : .clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .keyboardShortcut(page.shortcut, modifiers: .command)
        .accessibilityLabel(Text(verbatim: page.title))
        .accessibilityValue(count > 0 ? Text("\(count) suggestions") : Text(verbatim: ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
