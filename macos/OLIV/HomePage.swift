// Home answers three questions: is OLIV ready, which key do I hold, and what
// did it just type. When it is not ready, it says what is wrong in plain words
// and offers the one button that puts it right.

import AppKit
import SwiftUI

// MARK: - State

/// Whether dictation works now, and if not, the first thing in its way. Home,
/// the menu, the menu-bar icon and the pill all read this one answer.
enum HomeState: Equatable {
    case ready
    /// The user paused listening.
    case paused
    /// Everything is given; OLIV opens itself again in a moment to use it.
    case reopening
    case permission(PermissionKind)
    /// OLIV X1 is not on this Mac yet; never `.ready` inside.
    case model(ModelStoreState)
    /// The model is here, but OLIV's own programs do not run on this Mac.
    case cannotStart
    case serverNotSet
    case serverUnreachable(host: String)

    static func current(missing: [PermissionKind], reopening: Bool = false, place: DictationPlace, model: ModelStoreState,
                        cannotStart: Bool = false, serverHost: String?, serverSet: Bool, serverUnreachable: Bool,
                        listening: Bool) -> HomeState {
        if reopening { return .reopening }
        // A download is long: it is worth telling first, and a permission can
        // be given while it runs.
        if place == .thisMac, case .downloading = model { return .model(model) }
        // Without Accessibility the text can still be copied, so whatever
        // leaves no text at all comes before it, unless more is missing: then
        // they are asked for in the order of the first run.
        let next = PermissionKind.firstRunOrder.first(where: missing.contains)
        if let next, missing != [.accessibility] { return .permission(next) }
        switch place {
        case .thisMac:
            if model != .ready { return .model(model) }
            if cannotStart { return .cannotStart }
        case .server:
            if !serverSet || serverHost == nil { return .serverNotSet }
        }
        if let next { return .permission(next) }
        if !listening { return .paused }
        if place == .server, serverUnreachable, let serverHost { return .serverUnreachable(host: serverHost) }
        return .ready
    }

    @MainActor
    static func current(appState: AppState, settings: OLIVSettings, permissions: PermissionsModel,
                        store: ModelStore) -> HomeState {
        current(missing: permissions.missing, reopening: permissions.reopening, place: settings.place, model: store.state,
                cannotStart: store.cannotStart != nil, serverHost: settings.serverHost, serverSet: settings.olivAPIConfiguration != nil,
                serverUnreachable: appState.serverUnreachable, listening: appState.dictationEnabled)
    }

    var title: String {
        switch self {
        case .ready: return String(localized: "Ready", comment: "Home: OLIV can be used now")
        case .paused: return String(localized: "Paused", comment: "Home: OLIV does not listen because the user paused it")
        case .reopening: return ReopeningNote.title
        case .permission(.microphone): return String(localized: "OLIV can’t hear you yet")
        case .permission(.inputMonitoring): return String(localized: "OLIV can’t tell when you press the key")
        case .permission(.accessibility): return String(localized: "OLIV can’t type for you yet")
        case .model(let state): return DownloadMessage(state, total: 0).title
        case .cannotStart: return String(localized: "OLIV X1 won’t start")
        case .serverNotSet: return String(localized: "No server yet")
        case .serverUnreachable: return String(localized: "Can’t reach the server")
        }
    }

    /// What to do about it. nil when Home shows the key instead. `oldModels`:
    /// what the models of OLIV 0.2 take on this Mac.
    func detail(total: Int64, oldModels: Int64 = 0) -> String? {
        switch self {
        case .ready: return nil
        case .paused: return String(localized: "OLIV is having a nap. The key does nothing for now.")
        case .reopening: return ReopeningNote.why
        case .permission(let kind): return PermissionHelp.box.text(kind)
        case .model(let state): return DownloadMessage(state, total: total, oldModels: oldModels).detail
        case .cannotStart: return String(localized: "Try again. Still stuck? Install OLIV again.")
        case .serverNotSet: return String(localized: "Add your server’s address and key, or use this Mac instead.")
        case .serverUnreachable(let host):
            return String(localized: "\(host) isn’t answering. Check your internet, or use this Mac instead.")
        }
    }

    enum Action: Equatable {
        case listen, reopen, allow(PermissionKind), download, removeOldModelsAndDownload, pauseDownload, startAgain, serverSettings,
             askServerAgain
    }

    /// On that button while OLIV X1 is given another try.
    static var trying: String { String(localized: "One moment…", comment: "On the button that was just pressed: OLIV X1 is starting") }

    /// The one button that solves it, with its label.
    func action(total: Int64, oldModels: Int64 = 0) -> (action: Action, title: String)? {
        switch self {
        case .ready: return nil
        case .paused: return (.listen, String(localized: "Start listening"))
        case .reopening: return (.reopen, String(localized: "Open OLIV again"))
        case .permission(let kind): return (.allow(kind), PermissionHelp.box.button)
        case .model(let state):
            let message = DownloadMessage(state, total: total, oldModels: oldModels)
            let action = message.pauses ? Action.pauseDownload : message.removesOldModels ? .removeOldModelsAndDownload : .download
            return message.button.map { (action, $0) }
        case .cannotStart: return (.startAgain, String(localized: "Try again"))
        case .serverNotSet: return (.serverSettings, String(localized: "Open Settings"))
        case .serverUnreachable: return (.askServerAgain, String(localized: "Try again"))
        }
    }

    /// Dictation can start, or only waits for the user to say so.
    var works: Bool { self == .ready || self == .paused }

    var mood: Mascot.Mood {
        switch self {
        case .ready: return .wave
        case .paused: return .sleep
        case .reopening: return .love
        // On its way, or simply not begun: nothing is wrong.
        case .model(.missing), .model(.downloading), .model(.verifying): return .wave
        case .model(.paused): return .sleep
        case .permission, .model, .cannotStart, .serverNotSet, .serverUnreachable: return .shock
        }
    }

    /// The menu-bar icon while nothing is being dictated.
    var symbolName: String {
        switch self {
        case .ready: return "mic"
        case .paused: return "mic.slash"
        case .reopening: return "arrow.clockwise"
        case .model(.downloading), .model(.verifying): return "arrow.down.circle"
        case .permission, .model, .cannotStart, .serverNotSet, .serverUnreachable: return "exclamationmark.triangle"
        }
    }

    /// Why a press of the key can't start a dictation, for the pill. nil when
    /// it can. A missing Accessibility grant still lets the text be copied, and
    /// a server that did not answer a minute ago may answer now.
    func pressNotice(total: Int64) -> HUDNotice? {
        switch self {
        case .model(.downloading), .model(.verifying):
            return HUDNotice(title: title, text: detail(total: total) ?? "", symbol: symbolName)
        case .permission(.microphone), .model, .cannotStart, .serverNotSet:
            return HUDNotice(title: title, text: String(localized: "Open OLIV from the menu bar to fix it"),
                             symbol: symbolName)
        case .ready, .paused, .reopening, .permission, .serverUnreachable: return nil
        }
    }
}

/// The download in words, the same on Home and in the first run.
struct DownloadMessage: Equatable {
    let title: String
    let detail: String
    /// nil while there is nothing to press.
    let button: String?
    /// The button pauses the download instead of starting it.
    var pauses = false
    /// The button makes room with what OLIV 0.2 left, then downloads.
    var removesOldModels = false
    /// nil when there is no bar to show.
    var fraction: Double?

    init(_ state: ModelStoreState, total: Int64, oldModels: Int64 = 0) {
        switch state {
        case .missing, .ready:
            title = String(localized: "OLIV X1 isn’t on this Mac yet")
            detail = String(localized: "It turns your voice into text, right on your Mac. Download it once, then it works without the internet.")
            button = String(localized: "Download (\(ByteText.size(total)))", comment: "%@ is a size such as 4.0 GB")
        case .downloading(let received, let total):
            title = String(localized: "Downloading OLIV X1")
            detail = ByteText.progress(received, of: total)
            button = String(localized: "Pause", comment: "Button: pause the download")
            pauses = true
            fraction = Self.fraction(received, total)
        case .paused(let received, let total):
            title = String(localized: "The download is paused")
            detail = ByteText.progress(received, of: total)
            button = String(localized: "Resume", comment: "Button: go on with a paused download")
            fraction = Self.fraction(received, total)
        case .verifying:
            title = String(localized: "Making sure it all arrived")
            detail = String(localized: "Almost done.")
            button = nil
            fraction = 1
        case .failed(let failure):
            switch failure {
            case .offline:
                title = String(localized: "No internet right now")
                detail = String(localized: "Check your internet. The download picks up where it left off.")
                button = String(localized: "Resume", comment: "Button: go on with a paused download")
            case .server(let code):
                title = String(localized: "The download won’t start")
                detail = String(localized: "The download site isn’t answering (\(String(code))). Give it a minute, then try again.")
                button = String(localized: "Try again")
            case .notEnoughSpace(let needed, let free):
                title = String(localized: "Not enough space on this Mac")
                if oldModels > 0 {
                    detail = String(localized: "It needs \(ByteText.size(needed)), but only \(ByteText.size(free)) is free. The older OLIV left \(ByteText.size(oldModels)) of files you no longer need.",
                                    comment: "%@ are sizes such as 4.0 GB")
                    button = String(localized: "Remove them and download", comment: "Button: the files the older OLIV left")
                    removesOldModels = true
                } else {
                    detail = String(localized: "It needs \(ByteText.size(needed)), but only \(ByteText.size(free)) is free. Make some room, then try again.")
                    button = String(localized: "Try again")
                }
            case .damaged:
                title = String(localized: "The file broke on the way")
                detail = String(localized: "Sorry about that. Download it once more.")
                button = String(localized: "Download again")
            case .cannotWrite:
                title = String(localized: "OLIV can’t save the file")
                detail = String(localized: "The disk may be full or locked. Have a look, then try again.")
                button = String(localized: "Try again")
            }
        }
    }

    private static func fraction(_ received: Int64, _ total: Int64) -> Double {
        total > 0 ? Double(received) / Double(total) : 0
    }
}

/// Sizes the way Finder counts them (1 GB = 1,000,000,000 bytes), always
/// rounded down: "4.0 of 4.0 GB" while bytes are still missing would be a lie.
enum ByteText {
    static func size(_ bytes: Int64) -> String {
        bytes < 1_000_000_000 ? "\(max(0, bytes) / 1_000_000) MB" : tenths(bytes) + " GB"
    }

    /// "2.3 of 4.0 GB", "350 MB of 4.0 GB".
    static func progress(_ received: Int64, of total: Int64) -> String {
        let done = received < 1_000_000_000 || total < 1_000_000_000 ? size(received) : tenths(received)
        return String(localized: "\(done) of \(size(total))", comment: "How much is downloaded: 2.3 of 4.0 GB")
    }

    private static func tenths(_ bytes: Int64) -> String {
        let tenths = bytes / 100_000_000
        return "\(tenths / 10).\(tenths % 10)"
    }
}

// MARK: - Is the server there

typealias ServerPing = (OLIVAPIConfiguration) async -> Bool

enum ServerReach {
    /// Asks without sending any sound or text.
    static func answers(_ configuration: OLIVAPIConfiguration) async -> Bool {
        do {
            try await OLIVAPIClient(configuration: configuration).health()
            return true
        } catch {
            return Task.isCancelled
        }
    }
}

// MARK: - The page

struct HomePage: View {
    @ObservedObject var firstRun: FirstRunModel
    let fixing: FixingModel
    /// The window has just opened.
    var greets = false
    let checkServer: ServerPing
    let open: (MainPage) -> Void

    @EnvironmentObject private var coordinator: AppDelegate
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var permissions: PermissionsModel
    @EnvironmentObject private var store: ModelStore

    @State private var tryText = ""
    @State private var askedServer = 0
    /// OLIV X1 has arrived while this page was open.
    @State private var arrived = false

    private var state: HomeState {
        .current(appState: appState, settings: settings, permissions: permissions, store: store)
    }

    var body: some View {
        PermissionScroll {
            VStack(alignment: .leading, spacing: 0) {
                if firstRun.showsWhatChanged {
                    WhatChangedNote(place: settings.place) { firstRun.dismissWhatChanged() }
                        .padding(.bottom, 14)
                }
                StatusHeader(state: state, chord: settings.hotkeyChord, total: store.totalBytes, oldModels: store.oldModelsBytes,
                             minutesLeft: store.minutesLeft, busy: coordinator.startsAgain, firstTime: firstRun.justFinished && state == .ready,
                             arrived: arrived && state == .ready, greets: greets, act: act)
                // Only where speaking gives text: anywhere else it would be a trap.
                if state == .ready || !tryText.isEmpty {
                    OLIVTextField(label: String(localized: "Try it here"), text: $tryText,
                                  prompt: String(localized: "Click here and say “I’ll forward the email and put it in the calendar”"),
                                  style: .large, clearButton: true)
                        .padding(.top, 16)
                }
                Spacer().frame(height: 20)
                RecentTexts(fixing: fixing, works: state.works)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 22)
        }
        .task(id: ServerQuestion(configuration: settings.place == .server ? settings.olivAPIConfiguration : nil,
                                 asked: askedServer, dictations: appState.dictationCount)) {
            await watchServer()
        }
        .onChange(of: store.isReady) { _, ready in arrived = ready }
        .onChange(of: appState.dictationCount) {
            firstRun.endFarewell()
            arrived = false
        }
        .onDisappear { firstRun.endFarewell() }
    }

    private struct ServerQuestion: Equatable {
        let configuration: OLIVAPIConfiguration?
        let asked: Int
        /// A dictation that went through answers the question as well.
        let dictations: Int
    }

    private func watchServer() async {
        guard settings.place == .server, let configuration = settings.olivAPIConfiguration else {
            appState.serverUnreachable = false
            return
        }
        while !Task.isCancelled {
            let answers = await checkServer(configuration)
            guard !Task.isCancelled else { return }
            if appState.serverUnreachable == answers { appState.serverUnreachable = !answers }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func act(_ action: HomeState.Action) {
        switch action {
        case .listen: appState.dictationEnabled = true
        case .reopen: coordinator.reopenNow()
        case .allow(let kind): permissions.ask(for: kind)
        case .download: store.startDownload()
        case .removeOldModelsAndDownload: store.removeOldModelsAndDownload()
        case .pauseDownload: store.pauseDownload()
        case .startAgain: coordinator.startModelAgain()
        case .serverSettings: open(.settings)
        case .askServerAgain: askedServer += 1
        }
    }
}

/// One line for people who come from the old app, once.
struct WhatChangedNote: View {
    let place: DictationPlace
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: Self.text(place))
                .textSize(12.5)
                .foregroundStyle(WindowStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").textSize(11, .semibold).foregroundStyle(WindowStyle.dim)
                        .padding(4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(WindowStyle.selected.opacity(0.5),
                    in: RoundedRectangle(cornerRadius: SettingsStyle.noteCorner, style: .continuous))
    }

    static func text(_ place: DictationPlace) -> String {
        place == .server
            ? String(localized: "What’s new: everything is in this one window.")
            : String(localized: "What’s new: everything is in this one window, and OLIV now listens with its very own OLIV X1.")
    }
}

/// The mascot, the state in a few words, and what to do.
private struct StatusHeader: View {
    let state: HomeState
    let chord: HotkeyChord
    let total: Int64
    var oldModels: Int64 = 0
    var minutesLeft: Int?
    /// The button was pressed and its work is not done.
    var busy = false
    /// Right after the first run: thanks, and where OLIV went.
    let firstTime: Bool
    let arrived: Bool
    let greets: Bool
    let act: (HomeState.Action) -> Void
    @EnvironmentObject private var permissions: PermissionsModel
    @Environment(\.tightPage) private var tight

    var body: some View {
        switch state {
        case .permission:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 14) {
                    Mascot(mood: state.mood, height: tight ? 64 : 84)
                    title
                }
                // As in the first run, but only what is missing.
                PermissionList(kinds: PermissionKind.firstRunOrder.filter(permissions.missing.contains)).guideWidth()
            }
        case .reopening:
            HStack(alignment: .center, spacing: 14) {
                Mascot(mood: state.mood, cheers: true)
                VStack(alignment: .leading, spacing: 6) {
                    title
                    ReopeningNote()
                }
            }
        case .model(let model):
            if let scene = DownloadScene(model, total: total, minutesLeft: minutesLeft) {
                VStack(alignment: .leading, spacing: 8) {
                    title
                    scene.guideWidth()
                    if let (action, title) = state.action(total: total), action == .pauseDownload {
                        Button { act(action) } label: { Text(verbatim: title) }.buttonStyle(TextButtonStyle())
                    } else {
                        button
                    }
                }
            } else {
                line
            }
        default: line
        }
    }

    private var title: some View {
        Text(verbatim: firstTime ? String(localized: "You’re all set!", comment: "Home, right after the first run")
                                 : state.title)
            .textSize(21, .bold)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var button: some View {
        if let (action, title) = state.action(total: total, oldModels: oldModels) {
            // Pressing it again while it works does nothing.
            Button { act(action) } label: { Text(verbatim: busy ? HomeState.trying : title) }
                .buttonStyle(MainButtonStyle())
                .padding(.top, 4)
        }
    }

    private var line: some View {
        HStack(alignment: .center, spacing: 14) {
            Mascot(mood: firstTime ? .wai : arrived ? .party : state.mood, greets: greets, cheers: firstTime || arrived)
            VStack(alignment: .leading, spacing: 6) {
                title
                if state == .ready { KeyLine.hold(chord) }
                if let detail = firstTime
                    ? String(localized: "Close this window any time. OLIV waits in the menu bar at the top of the screen.")
                    : state.detail(total: total, oldModels: oldModels) {
                    Text(verbatim: detail)
                        .textSize(13.5)
                        .foregroundStyle(WindowStyle.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                button
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 100)
    }
}

private extension View {
    /// As wide as in the first run.
    func guideWidth() -> some View { frame(maxWidth: 400, alignment: .leading) }
}

// MARK: - Recent texts

private struct RecentTexts: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: OLIVSettings

    @ObservedObject var fixing: FixingModel
    /// Speaking gives text now.
    let works: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent texts")
                .textSize(12.5, .semibold)
                .foregroundStyle(WindowStyle.dim)
                .accessibilityAddTraits(.isHeader)
            let entries = appState.transcripts.entries
            VStack(alignment: .leading, spacing: 0) {
                if entries.isEmpty {
                    empty.padding(.horizontal, 13).padding(.vertical, 8)
                }
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id { Rectangle().fill(WindowStyle.line).frame(height: 1) }
                    RecentRow(entry: entry, fixing: fixing)
                }
            }
            .background(WindowStyle.field, in: RoundedRectangle(cornerRadius: SettingsStyle.boxCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: SettingsStyle.boxCorner, style: .continuous).strokeBorder(WindowStyle.line))
        }
    }

    private var empty: some View {
        settings.historyEnabled
            ? EmptyNote(mood: works ? .laugh : .sleep, title: Text("Nothing here yet"),
                        detail: Text("What you say shows up here. It’s gone when you quit OLIV."))
            : EmptyNote(mood: .ok, title: Text("OLIV isn’t keeping your texts"),
                        detail: Text("Want the last 10 here? You can turn that on in Settings."))
    }
}

/// The text being put right, and what each repaired text taught OLIV.
@MainActor
final class FixingModel: ObservableObject {
    @Published private(set) var editing: UUID?
    @Published var draft = ""
    /// By text; an empty list means it was repaired and nothing was new.
    @Published private(set) var lessons: [UUID: [WordFix.Learned]] = [:]

    func begin(_ entry: TranscriptLog.Entry) {
        editing = entry.id
        draft = entry.text
        lessons[entry.id] = nil
    }

    func cancel() { editing = nil }

    func save(_ entry: TranscriptLog.Entry, appState: AppState, settings: OLIVSettings) {
        editing = nil
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != entry.text else { return }
        appState.replaceTranscript(entry.id, with: text)
        lessons[entry.id] = WordFix.learn(from: entry.text, to: text, in: settings)
    }

    func undo(_ entry: TranscriptLog.Entry, settings: OLIVSettings) {
        lessons[entry.id]?.reversed().forEach { WordFix.forget($0, in: settings) }
        lessons[entry.id] = nil
    }

    /// "Got it! From now on OLIV spells “Grafana” right."
    static func text(for learned: [WordFix.Learned]) -> String {
        guard !learned.isEmpty else { return String(localized: "Fixed. No new word to remember this time.") }
        let words = learned.map { "“\($0.entry.word)”" }.joined(separator: ", ")
        return String(localized: "Got it! OLIV will remember \(words).", comment: "%@ is one or more words in quotes")
    }
}

private struct RecentRow: View {
    let entry: TranscriptLog.Entry
    @ObservedObject var fixing: FixingModel

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: OLIVSettings
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if fixing.editing == entry.id { editor } else { row }
            if let learned = fixing.lessons[entry.id] { lesson(learned) }
        }
        .padding(.horizontal, 13).padding(.vertical, 6)
    }

    private var row: some View {
        // The actions go below the text when there is no room beside it.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                text.frame(minWidth: 220, idealWidth: 220, maxWidth: .infinity, alignment: .leading)
                actions
            }
            VStack(alignment: .leading, spacing: 0) {
                text.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                actions
            }
        }
    }

    private var text: some View {
        Text(verbatim: entry.text)
            .textSize(13.5)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .help(entry.text)
    }

    private var actions: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            TimelineView(.everyMinute) { timeline in
                Text(verbatim: Self.time(entry.date, now: timeline.date))
                    .textSize(12)
                    .foregroundStyle(WindowStyle.dim)
                    .monospacedDigit()
            }
            Button(copied ? "Copied" : "Copy", action: copy)
                .accessibilityLabel(Text("Copy: \(entry.text)"))
            Button("Fix a word") { fixing.begin(entry) }
                .accessibilityLabel(Text("Fix a word: \(entry.text)"))
                .accessibilityHint("OLIV will remember the word you fix.")
        }
        .buttonStyle(TextButtonStyle())
        .fixedSize()
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            OLIVTextField(label: String(localized: "Fix a word"), text: $fixing.draft, fill: SettingsStyle.canvas,
                          maxLines: 8, focusAtOnce: true, onSubmit: save, onCancel: { fixing.cancel() })
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Fix the wrong word. OLIV will remember it.")
                    .textSize(12)
                    .foregroundStyle(WindowStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel") { fixing.cancel() }
                Button("Save", action: save)
            }
            .buttonStyle(TextButtonStyle())
        }
        .padding(.vertical, 5)
    }

    private func lesson(_ learned: [WordFix.Learned]) -> some View {
        HStack(spacing: 8) {
            if learned.isEmpty {
                Image(systemName: "checkmark.circle.fill")
                    .textSize(12)
                    .foregroundStyle(SettingsStyle.accent)
                    .accessibilityHidden(true)
            } else {
                Mascot(mood: .love, height: 40, cheers: true)
            }
            Text(verbatim: FixingModel.text(for: learned))
                .textSize(12.5)
                .foregroundStyle(WindowStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
            if !learned.isEmpty {
                Button("Undo") { fixing.undo(entry, settings: settings) }
                    .buttonStyle(TextButtonStyle())
                    .accessibilityHint("Takes the word out of My words again.")
            }
        }
    }

    private func save() { fixing.save(entry, appState: appState, settings: settings) }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }

    static func time(_ date: Date, now: Date) -> String {
        now.timeIntervalSince(date) < 60
            ? String(localized: "Just now")
            : date.formatted(.dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
    }
}
