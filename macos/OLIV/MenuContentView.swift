// The menu under the menu-bar icon: the state and the key, and the few things
// used every day. Everything else is in the window.

import SwiftUI

struct MenuContentView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: OLIVSettings
    @ObservedObject var permissions: PermissionsModel
    @ObservedObject var store: ModelStore
    @ObservedObject var coordinator: AppDelegate

    private var state: HomeState {
        .current(appState: appState, settings: settings, permissions: permissions, store: store)
    }

    var body: some View {
        Text(verbatim: Self.statusLine(appState.status, state, key: settings.hotkeyChord))
        Divider()

        KeptRecordingsMenuItems()
        Button("Open OLIV") { coordinator.showMainWindow() }
        Button("Copy last text") {
            if let entry = appState.transcripts.entries.first { coordinator.copyTranscript(entry) }
        }
        .disabled(appState.transcripts.entries.isEmpty)
        Button(appState.dictationEnabled ? "Pause listening" : "Start listening") {
            appState.dictationEnabled.toggle()
        }

        Divider()
        Button("Check for Updates…") { coordinator.checkForUpdates() }
            .disabled(!coordinator.canCheckForUpdates)
        Button("Quit OLIV") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    /// "Ready · hold Right ⌥", "Listening", "The download is paused".
    static func statusLine(_ status: DictationStatus, _ state: HomeState, key: HotkeyChord?) -> String {
        switch status {
        case .recording: return DictationMode.dictate.listeningLabel
        case .processing: return status.label
        case .idle:
            guard state == .ready, let key else { return state.title }
            return String(localized: "Ready · hold \(key.shortLabel)", comment: "First line of the menu; %@ is the key to hold, such as Right ⌥")
        }
    }
}
