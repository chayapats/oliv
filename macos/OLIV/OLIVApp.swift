// OLIV — Thai+English push-to-talk dictation.
//
// The app lives in the menu bar and has one window (MainWindow.swift). This
// Swift app owns ALL macOS integration — the menu, the window, the push-to-talk
// hotkey, audio capture, paste-at-cursor — and delegates text and transport to
// a Rust worker and the model to a lazy native helper.

import SwiftUI

// NOTE: `@main` lives on OLIVMain (OLIVMain.swift), not here — it intercepts
// `--e2e-file` for the headless latency harness BEFORE any SwiftUI scene builds,
// then hands off to `OLIVApp.main()` for the normal menu-bar launch.
struct OLIVApp: App {
    // The coordinator (W3-T4) owns AppState, the settings/permissions/model
    // stores, the DictationController and the window. Constructed by SwiftUI as
    // the NSApplicationDelegate; it starts the pipeline and opens the window in
    // applicationDidFinishLaunching.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(TextScale.key) private var textScale = 1.0

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(appState: appDelegate.appState, settings: appDelegate.settings,
                            permissions: appDelegate.permissions, store: appDelegate.store,
                            coordinator: appDelegate)
        } label: {
            // The app's only always-visible surface: the icon doubles as the
            // recording-state indicator and says when something is in the way.
            MenuBarLabel(appState: appDelegate.appState, settings: appDelegate.settings,
                         permissions: appDelegate.permissions, store: appDelegate.store)
        }
        // The main menu, there while the window is open.
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.showMainWindow(.settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .toolbar) {
                Button("Larger Text") { textScale = TextScale.next(after: textScale) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(textScale >= TextScale.steps.last!)
                Button("Smaller Text") { textScale = TextScale.previous(before: textScale) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(textScale <= TextScale.steps.first!)
                Button("Normal Text Size") { textScale = 1 }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(textScale == 1)
                Divider()
            }
            CommandGroup(replacing: .help) {
                Link("OLIV on GitHub", destination: URL(string: "https://github.com/chayapats/oliv")!)
            }
        }
    }
}

/// The menu-bar icon: what a dictation is doing, or, between dictations,
/// whether one could start.
struct MenuBarLabel: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: OLIVSettings
    @ObservedObject var permissions: PermissionsModel
    @ObservedObject var store: ModelStore

    private var state: HomeState {
        .current(appState: appState, settings: settings, permissions: permissions, store: store)
    }

    var body: some View {
        Image(systemName: appState.status == .idle ? state.symbolName : appState.status.symbolName)
            .accessibilityLabel(Text(verbatim: "OLIV: \(MenuContentView.statusLine(appState.status, state, key: nil))"))
    }
}
