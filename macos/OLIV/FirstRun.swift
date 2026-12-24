// The first run: permissions, the download, a first sentence. It happens in the
// window's Home page, one thing at a time, and is over once a sentence has been
// spoken into it.
//
// Who sees what is decided once, at launch (`LaunchHistory`): a new user gets
// all three steps, someone who updated from the old app only what they lack and
// one line on what changed, and everybody else goes straight to Home. If
// something is missing later, Home says so; the first run does not come back.

import AppKit
import SwiftUI

// MARK: - Who is this

/// How this launch relates to the ones before it.
enum Arrival: Equatable {
    /// OLIV has never run on this Mac.
    case fresh
    /// A first run that was not finished: macOS itself restarts an app when
    /// Input Monitoring is allowed.
    case started
    /// An older OLIV without the one window was here (0.2.2 and before).
    case fromOldApp
    /// The first launch of a new version.
    case updated
    case known
}

/// Remembers the first run and the version. Read it before `OLIVSettings`
/// exists: that one writes its defaults at once, after which a new Mac looks
/// like one with an older OLIV.
struct LaunchHistory {
    static let firstRunKey = "oliv.firstRun"
    static let versionKey = "oliv.lastVersion"
    /// Every older OLIV wrote at least one of the first two at its first launch.
    static let oldAppKeys = ["oliv.undoHotkey", "oliv.dictionaryEntries", "oliv.hotkey", "oliv.engine",
                             "oliv.vocabulary", "oliv.replacements", "oliv.cleanupEnabled", "oliv.removeFillers"]

    let arrival: Arrival
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard,
         version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") {
        self.defaults = defaults
        switch defaults.string(forKey: Self.firstRunKey) {
        case "new": arrival = .started
        case "old": arrival = .fromOldApp
        case "done": arrival = defaults.string(forKey: Self.versionKey) == version ? .known : .updated
        default:
            let old = Self.oldAppKeys.contains { defaults.object(forKey: $0) != nil }
            arrival = old ? .fromOldApp : .fresh
            defaults.set(old ? "old" : "new", forKey: Self.firstRunKey)
        }
        defaults.set(version, forKey: Self.versionKey)
    }

    func finish() { defaults.set("done", forKey: Self.firstRunKey) }

    /// Open the window at launch? Whoever opens OLIV wants to see it. Only the
    /// Mac starting OLIV by itself after a login stays quiet, unless OLIV was
    /// just updated or can't work yet.
    static func opensWindow(arrival: Arrival, atLogin: Bool, works: Bool) -> Bool {
        !atLogin || arrival != .known || !works
    }

    /// Started by macOS as a login item, not by the user.
    static var startedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

// MARK: - The steps

@MainActor
final class FirstRunModel: ObservableObject {
    enum Step: Equatable { case permissions, model, firstSentence }

    /// Fixed at launch, so "2 of 3" keeps its meaning.
    @Published private(set) var steps: [Step]
    /// The model step is where a server can be chosen instead.
    @Published var choosesServer = false
    @Published private(set) var serverConfirmed: Bool
    @Published private(set) var showsWhatChanged: Bool
    /// What landed in the last step's field.
    @Published var sentence = ""
    /// Held the key and nothing came of it, in the last step.
    @Published private(set) var emptyTries = 0
    /// Home says thanks once: until the next dictation, or a look at another page.
    @Published private(set) var justFinished = false
    /// Dictations before the last step began.
    private var dictationsBefore: Int?
    private let onFinish: () -> Void

    init(arrival: Arrival, permissionsGranted: Bool, place: DictationPlace, modelReady: Bool, serverSet: Bool,
         onFinish: @escaping () -> Void) {
        let placeReady = place == .server ? serverSet : modelReady
        steps = Self.steps(arrival: arrival, permissionsGranted: permissionsGranted, placeReady: placeReady)
        serverConfirmed = place == .server && serverSet
        showsWhatChanged = arrival == .fromOldApp
        self.onFinish = onFinish
        if steps.isEmpty { onFinish() }
    }

    /// Who sees which steps.
    static func steps(arrival: Arrival, permissionsGranted: Bool, placeReady: Bool) -> [Step] {
        switch arrival {
        case .fresh:
            return permissionsGranted && placeReady ? [] : [.permissions, .model, .firstSentence]
        case .started:
            return [.permissions, .model, .firstSentence]
        case .fromOldApp:
            return (permissionsGranted ? [] : [.permissions]) + (placeReady ? [] : [.model])
        case .updated, .known:
            return []
        }
    }

    var isActive: Bool { !steps.isEmpty }

    /// The first step that is not done. nil: all are, except a sentence that
    /// only "Start using" ends.
    func current(permissionsGranted: Bool, place: DictationPlace, modelReady: Bool) -> Step? {
        steps.first { step in
            switch step {
            case .permissions: return !permissionsGranted
            case .model: return !(place == .server ? serverConfirmed : modelReady)
            case .firstSentence: return true
            }
        }
    }

    /// "2 of 3"; nothing to count when there is only one step.
    func counter(_ step: Step) -> String? {
        guard steps.count > 1, let index = steps.firstIndex(of: step) else { return nil }
        return String(localized: "\(index + 1) of \(steps.count)", comment: "First run: step 2 of 3")
    }

    func confirmServer() {
        serverConfirmed = true
        choosesServer = false
    }

    func beginSentence(dictations: Int) {
        if dictationsBefore == nil { dictationsBefore = dictations }
    }

    /// A dictation went through since the last step began. Typing in the field
    /// does not count: this step shows that speaking works.
    func hasSpoken(dictations: Int) -> Bool { dictations > (dictationsBefore ?? dictations) }

    /// Asking for a sentence that can't arrive would be a trap: the last step
    /// says what Home would say until it can.
    static func obstacle(_ state: HomeState, spoken: Bool) -> HomeState? {
        !spoken && (state == .paused || state == .cannotStart) ? state : nil
    }

    func dictationEnded(dictations: Int) {
        if !hasSpoken(dictations: dictations) { emptyTries += 1 }
    }

    func finish() {
        guard isActive else { return }
        justFinished = steps.contains(.firstSentence)
        steps = []
        onFinish()
    }

    func endFarewell() { if justFinished { justFinished = false } }

    func dismissWhatChanged() { showsWhatChanged = false }
}

// MARK: - The view

struct FirstRunView: View {
    @ObservedObject var model: FirstRunModel
    /// The window has just opened.
    var greets = false

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var permissions: PermissionsModel
    @EnvironmentObject private var store: ModelStore
    @Environment(\.textScale) private var scale

    /// OLIV X1 has arrived while this page was open.
    @State private var arrived = false

    private var step: FirstRunModel.Step? {
        model.current(permissionsGranted: permissions.allGranted, place: settings.place, modelReady: store.isReady)
    }

    /// Why no sentence can arrive in the last step.
    private var obstacle: HomeState? {
        FirstRunModel.obstacle(.current(appState: appState, settings: settings, permissions: permissions, store: store),
                               spoken: model.hasSpoken(dictations: appState.dictationCount))
    }

    private func mood(_ step: FirstRunModel.Step) -> Mascot.Mood {
        switch step {
        case .permissions: return permissions.reopening ? .love : .wave
        case .model: return settings.place == .thisMac ? HomeState.model(store.state).mood : .wave
        case .firstSentence: return obstacle?.mood ?? (spoke ? .ok : arrived ? .party : .wave)
        }
    }

    /// The download has an olive of its own, on the bar.
    private func hasOlive(_ step: FirstRunModel.Step, height: CGFloat) -> Bool {
        switch step {
        // Beside the title, where it costs the page little.
        case .permissions: return false
        // The fields for a server need the room.
        case .model: return !model.choosesServer && DownloadScene(store.state, total: 0) == nil && height >= 400 * scale
        case .firstSentence: return height >= 400 * scale
        }
    }

    private var spoke: Bool { model.hasSpoken(dictations: appState.dictationCount) }

    var body: some View {
        GeometryReader { geo in
            // With large text the button of a later permission can be further
            // down than the window reaches.
            PermissionScroll {
                VStack(alignment: .leading, spacing: 10) {
                    if model.showsWhatChanged {
                        WhatChangedNote(place: settings.place).padding(.bottom, 6)
                    }
                    // For whoever can't read the rest of this page.
                    if step == model.steps.first { LanguageSwitch(page: .home, large: true).padding(.bottom, 4) }
                    if let step {
                        // With large text in a small window the step needs the room.
                        if hasOlive(step, height: geo.size.height) {
                            Mascot(mood: mood(step), greets: greets, cheers: arrived)
                        }
                        if step == .permissions {
                            PermissionStep(counter: model.counter(step), mood: mood(step), greets: greets,
                                           // One row less to look at once the first is given.
                                           hasOlive: geo.size.height >= 440 * scale)
                        } else if let counter = model.counter(step) {
                            Counter(text: counter)
                        }
                        switch step {
                        case .permissions: EmptyView()
                        case .model: ModelStep(model: model)
                        case .firstSentence:
                            if let obstacle {
                                ObstacleStep(model: model, state: obstacle)
                            } else {
                                SentenceStep(model: model, arrived: arrived)
                            }
                        }
                    }
                }
                .frame(maxWidth: 400, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        // Someone who only lacked a permission is done when it is there.
        .onChange(of: step, initial: true) { _, step in if step == nil { model.finish() } }
        .onChange(of: store.isReady) { _, ready in arrived = ready }
    }
}

/// "2 of 3".
private struct Counter: View {
    let text: String

    var body: some View {
        Text(verbatim: text).textSize(12, .semibold).foregroundStyle(SettingsStyle.accent).padding(.top, 2)
    }
}

private struct StepTitle: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .textSize(20, .bold)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct StepDetail: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .textSize(13)
            .foregroundStyle(WindowStyle.dim)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// All three, one at a time: what is done, the one to do now, what comes later.
private struct PermissionStep: View {
    let counter: String?
    let mood: Mascot.Mood
    let greets: Bool
    let hasOlive: Bool
    @EnvironmentObject private var permissions: PermissionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if hasOlive || permissions.reopening {
                    // A hop for every permission.
                    Mascot(mood: mood, height: permissions.reopening ? 100 : 72, greets: greets, news: permissions.missing.count)
                }
                VStack(alignment: .leading, spacing: 5) {
                    if let counter { Counter(text: counter) }
                    StepTitle(text: permissions.reopening ? ReopeningNote.title : String(localized: "First, three OKs from you"))
                }
            }
            if permissions.reopening { ReopeningNote() }
            PermissionList(kinds: PermissionKind.firstRunOrder)
        }
    }
}

private struct ModelStep: View {
    @ObservedObject var model: FirstRunModel
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var store: ModelStore
    @StateObject private var form = ServerForm(opens: .server)

    var body: some View {
        Group {
            if model.choosesServer || settings.place == .server { server } else { download }
        }
        // “This Mac”, picked in the server card.
        .onChange(of: settings.place) { _, place in if place == .thisMac { model.choosesServer = false } }
        .onChange(of: form.choice) { _, choice in if choice == .thisMac { model.choosesServer = false } }
    }

    private var download: some View {
        let message = DownloadMessage(store.state, total: store.totalBytes, oldModels: store.oldModelsBytes)
        return VStack(alignment: .leading, spacing: 10) {
            StepTitle(text: store.state == .missing ? String(localized: "Download OLIV X1") : message.title)
            if let scene = DownloadScene(store.state, total: store.totalBytes, minutesLeft: store.minutesLeft) {
                scene.padding(.top, 2)
            } else {
                StepDetail(text: message.detail)
            }
            if let button = message.button {
                if message.pauses {
                    Button { store.pauseDownload() } label: { Text(verbatim: button) }
                        .buttonStyle(TextButtonStyle())
                } else {
                    Button { message.removesOldModels ? store.removeOldModelsAndDownload() : store.startDownload() } label: {
                        Text(verbatim: button)
                    }
                        .buttonStyle(MainButtonStyle(wide: true))
                        .keyboardShortcut(.defaultAction)
                        .padding(.top, 6)
                }
            }
            if !message.pauses, store.state != .verifying {
                Button("I have an OLIV server") { model.choosesServer = true }
                    .buttonStyle(TextButtonStyle())
            }
        }
    }

    private var server: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepTitle(text: String(localized: "Use your OLIV server"))
            StepDetail(text: String(localized: "Once the test works, your voice and the words you taught OLIV go to that server. Nothing to download."))
            ServerSettingsView(form: form).padding(.top, 8)
            Button {
                // What was downloading or waiting for the network ends here.
                if !store.isReady { store.pauseDownload() }
                model.confirmServer()
            } label: { Text("Next") }
                .buttonStyle(MainButtonStyle(wide: true))
                .disabled(settings.place != .server || settings.olivAPIConfiguration == nil)
                .padding(.top, 6)
            Button("Download OLIV X1 to this Mac instead") {
                settings.place = .thisMac
                model.choosesServer = false
            }
            .buttonStyle(TextButtonStyle())
        }
    }
}

/// Instead of the first sentence, while none can arrive.
private struct ObstacleStep: View {
    @ObservedObject var model: FirstRunModel
    let state: HomeState
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var coordinator: AppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepTitle(text: state.title)
            if let detail = state.detail(total: 0) { StepDetail(text: detail) }
            if let (action, title) = state.action(total: 0) {
                Button {
                    if action == .startAgain { coordinator.startModelAgain() } else { appState.dictationEnabled = true }
                } label: { Text(verbatim: coordinator.startsAgain ? HomeState.trying : title) }
                    .buttonStyle(MainButtonStyle(wide: true))
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 6)
            }
            Button("Skip for now") { model.finish() }.buttonStyle(TextButtonStyle())
        }
    }
}

/// Done when a dictation has landed in the field.
private struct SentenceStep: View {
    @ObservedObject var model: FirstRunModel
    /// The download has just ended here.
    var arrived = false
    @EnvironmentObject private var coordinator: AppDelegate
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var store: ModelStore

    private var spoke: Bool { model.hasSpoken(dictations: appState.dictationCount) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if spoke {
                StepTitle(text: String(localized: "It works!", comment: "First run: the first sentence has arrived"))
                StepDetail(text: String(localized: "It’s the same in every app: click where you want to type, hold the key and speak."))
            } else {
                StepTitle(text: String(localized: "Say your first sentence"))
                if arrived { StepDetail(text: String(localized: "OLIV X1 is here. Now try it out!")) }
                KeyLine.holdAndSpeak(settings.hotkeyChord).foregroundStyle(WindowStyle.dim)
            }
            OLIVTextField(label: String(localized: "Try it here"), text: $model.sentence,
                          prompt: String(localized: "Try “I’ll forward the email”"),
                          style: .large, clearButton: true, focusAtOnce: true)
                .padding(.top, 2)
            if model.emptyTries > 0, !spoke {
                StepDetail(text: String(localized: "OLIV didn’t hear anything. Hold the key until you finish speaking, or pick another microphone in Settings."))
            }
            Button { model.finish() } label: { Text("Start using OLIV") }
                .buttonStyle(MainButtonStyle(wide: true))
                .disabled(!spoke || model.sentence.isEmpty)
                .padding(.top, 6)
            // Always: a keyboard without this key would leave nobody a way out.
            if !spoke {
                Button("Skip for now") { model.finish() }.buttonStyle(TextButtonStyle())
            }
        }
        .onAppear { model.beginSentence(dictations: appState.dictationCount) }
        .onChange(of: appState.status) { was, now in
            guard now == .idle, was != .idle else { return }
            // The count goes up in the same turn as the status.
            Task { model.dictationEnded(dictations: appState.dictationCount) }
        }
    }
}
