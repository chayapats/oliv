// "Settings": what people change, in the order they look for it, then where
// OLIV X1 runs, then a closed "Advanced" with everything else.

import AppKit
import ApplicationServices
import Combine
import CoreAudio
import SwiftUI

struct SettingsMainPage: View {
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var voice: VoiceEditSettings
    @State private var showsAdvanced: Bool

    init(showsAdvanced: Bool = false) { _showsAdvanced = State(initialValue: showsAdvanced) }

    var body: some View {
        SettingsPane {
            SettingsPageHeader(title: "Settings", subtitle: "Changes work right away", mascot: .ok)
            talkKeys
            SettingsCard(title: "Microphone") { MicrophonePicker() }
            textAndDisplay
            AppExceptionsCard()
            SettingsBox {
                SettingsRow(title: "Language", detail: "OLIV types Thai and English either way") { LanguageSwitch(page: .settings) }
                Divider()
                LaunchAtLoginToggle()
            }
            ServerSettingsView()
            SettingsDisclosure(title: "Advanced", subtitle: "You never have to open this",
                               isExpanded: $showsAdvanced) { AdvancedSettings() }
        }
    }

    private var talkKeys: some View {
        SettingsCard(title: "Key to hold while you speak") {
            ShortcutField(title: "Main key", detail: "Hold it, speak, let go", chord: settings.hotkeyChord) { chord in
                if let chord { settings.hotkeyID = chord.id }
            }
            if settings.hotkeyChord.typesText { typesALetter }
            Divider()
            ShortcutField(title: "Second key",
                          detail: voice.translateWithSecondary ? "Types English (Voice commands)" : "If you’d like another one",
                          chord: settings.hotkeySecondaryChord,
                          presets: VoiceEditSettings.secondKeySuggestions + ShortcutField.singleKeys.dropFirst(),
                          allowsNone: true) { settings.hotkeySecondaryID = $0?.id ?? "" }
            if settings.hotkeySecondaryChord?.typesText == true { typesALetter }
        }
    }

    private var typesALetter: some View {
        SettingsNotice(text: "This key also types a letter while you hold it. A key like Option or F5 works better.",
                       icon: "exclamationmark.triangle", warning: true)
    }

    private var textAndDisplay: some View {
        SettingsCard(title: "Text and display") {
            // Tidying up on this Mac always leaves them out.
            if settings.place == .server || !settings.cleanupEnabled {
                SettingsToggle(title: "Leave out “um” and “uh”", detail: "Also เอ่อ, อืม and other sounds that aren’t words",
                               isOn: $settings.removeFillers)
                Divider()
            }
            SettingsToggle(title: "Write Thai numbers as digits",
                           detail: settings.cleanupEnabled ? "สี่สิบห้า → 45, มากมาก → มากๆ"
                                                           : "Works when “Tidy up the text” in Advanced is on",
                           isOn: $settings.thaiFormat)
                .disabled(!settings.cleanupEnabled)
            Divider()
            SettingsToggle(title: "Show the small bar while I speak", detail: "So you know OLIV is listening",
                           isOn: $settings.showRecordingIndicator)
            Divider()
            SettingsToggle(title: "Show my words while I speak", detail: liveWordsDetail, isOn: $settings.livePreview)
                .disabled(!settings.showRecordingIndicator || settings.place == .server)
        }
    }

    private var liveWordsDetail: LocalizedStringKey {
        if settings.place == .server { return "Works when OLIV uses this Mac, not a server" }
        return settings.showRecordingIndicator ? "In the small bar. The finished text comes when you let go." : "Needs the small bar"
    }
}

// MARK: Microphone

private struct MicrophonePicker: View {
    @EnvironmentObject private var settings: OLIVSettings
    @State private var devices: [InputDevice] = []
    @State private var systemDefaultID: AudioDeviceID = 0
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        SettingsRow(title: "OLIV listens with") {
            Picker("OLIV listens with", selection: $settings.micDevice) {
                Text("This Mac’s microphone").tag(MicSelection.builtIn)
                if let name = devices.first(where: { $0.id == systemDefaultID })?.name {
                    Text("Same as macOS (\(name))").tag(MicSelection.systemDefault)
                } else {
                    Text("Same as macOS").tag(MicSelection.systemDefault)
                }
                if !devices.isEmpty {
                    Divider()
                    ForEach(devices) { device in
                        Text(verbatim: device.isBluetooth ? "\(device.name) (Bluetooth)" : device.name).tag(device.uid)
                    }
                }
                if isDisconnected { Text("Not connected").tag(settings.micDevice) }
            }
            .labelsHidden().pickerStyle(.menu).scaledMenu().frame(maxWidth: 260, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
        }
        .onAppear(perform: refresh).onReceive(tick) { _ in refresh() }
        if isDisconnected {
            SettingsNotice(text: "The microphone you picked isn’t connected. OLIV uses another one until it’s back.",
                           icon: "exclamationmark.triangle", warning: true)
        } else if AudioDevices.resolvesToBluetooth(selection: settings.micDevice, devices: devices, systemDefaultID: systemDefaultID) {
            SettingsNotice(text: "With a Bluetooth microphone, music sounds like a phone call while you speak. Start talking when the bar moves.",
                           icon: "exclamationmark.triangle", warning: true)
        }
    }

    private var isDisconnected: Bool {
        settings.micDevice != MicSelection.builtIn && settings.micDevice != MicSelection.systemDefault
            && !devices.contains { $0.uid == settings.micDevice }
    }

    private func refresh() {
        devices = AudioDevices.inputDevices()
        systemDefaultID = AudioDevices.systemDefaultInputID()
    }
}

// MARK: Open at login

/// macOS keeps this one, so the switch shows what macOS says.
private struct LaunchAtLoginToggle: View {
    @State private var isOn = LaunchAtLogin.isEnabled
    @State private var problem: String?

    var body: some View {
        SettingsToggle(title: "Open OLIV when I turn on this Mac",
                       isOn: Binding(get: { isOn }, set: set))
            .onAppear { isOn = LaunchAtLogin.isEnabled }
        if let problem {
            SettingsNotice(text: problem, icon: "exclamationmark.triangle", warning: true)
        } else if LaunchAtLogin.status == .requiresApproval {
            SettingsNotice(text: "Your Mac is waiting for your OK in \(SystemPath.loginItems.text()).",
                           icon: "exclamationmark.triangle", warning: true)
        }
    }

    private func set(_ on: Bool) {
        do {
            try LaunchAtLogin.setEnabled(on)
            problem = nil
        } catch {
            problem = String(localized: "Your Mac said no. Move OLIV to the Applications folder, then try again. (\(error.localizedDescription))")
        }
        isOn = LaunchAtLogin.isEnabled
    }
}

// MARK: Advanced

private struct AdvancedSettings: View {
    @EnvironmentObject private var settings: OLIVSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            typing
            sound
            ModelFilesCard()
            HelpCard()
        }
    }

    private var typing: some View {
        SettingsCard(title: "Text") {
            ShortcutField(title: "Take back the last text", detail: "Press once after OLIV has typed",
                          chord: settings.undoHotkeyChord, presets: [.defaultUndo], allowsNone: true) {
                settings.undoHotkeyID = $0?.id ?? ""
            }
            if let undo = settings.undoHotkeyChord, settings.activeChords.contains(undo) {
                SettingsNotice(text: "This is also a key you hold to speak. Choose another one.",
                               icon: "exclamationmark.triangle", warning: true)
            }
            Divider()
            SettingsToggle(title: "Tidy up the text", detail: "When off, you get the words exactly as OLIV heard them",
                           isOn: $settings.cleanupEnabled)
            Divider()
            SettingsToggle(title: "Spell names that are on screen", detail: screenNamesDetail, isOn: $settings.screenNames)
                .disabled(settings.place == .server || !settings.cleanupEnabled)
            if settings.screenNames, settings.place == .thisMac, !AXIsProcessTrusted() {
                SettingsNotice(text: "Allow it first in \(SystemPath.accessibility.text()).",
                               icon: "exclamationmark.triangle", warning: true)
            }
            Divider()
            SettingsToggle(title: "Keep the last 10 texts", detail: "So you can copy or fix them. They’re gone when you switch this off or quit OLIV.",
                           isOn: $settings.historyEnabled)
        }
    }

    private var screenNamesDetail: LocalizedStringKey {
        if settings.place == .server { return "Works when OLIV uses this Mac, not a server" }
        if !settings.cleanupEnabled { return "Works when “Tidy up the text” is on" }
        return "OLIV looks at the window you’re typing in while you speak. It saves and sends nothing, and skips passwords."
    }

    private var sound: some View {
        SettingsCard(title: "Sound") {
            SettingsToggle(title: "Ignore sound from this Mac", detail: "Keeps music and video out of your text. Not used with Bluetooth sound.",
                           isOn: $settings.echoCancellation)
            Divider()
            SettingsToggle(title: "Turn other sound down while I speak",
                           detail: settings.echoCancellation
                               ? "It comes back when you let go. With the switch above on, macOS may turn sound down by itself."
                               : "It comes back when you let go",
                           isOn: $settings.duckOtherAudio)
        }
    }
}

/// The one model on this Mac: how it is kept in memory, its size on disk, and
/// how to take it off or fetch it again.
struct ModelFilesCard: View {
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var models: ModelStore
    @State private var confirms: Confirmation?

    private enum Confirmation {
        case remove, downloadAgain, removeOld

        var question: LocalizedStringKey {
            switch self {
            case .remove: return "Remove OLIV X1 from this Mac?"
            case .downloadAgain: return "Download OLIV X1 again?"
            case .removeOld: return "Remove the files of older versions?"
            }
        }
    }

    var body: some View {
        SettingsCard(title: "OLIV X1 on this Mac") {
            SettingsRow(title: "Memory", detail: settings.cleanupMemoryMode == .memorySaver
                        ? "OLIV X1 rests after 30 seconds. The first words after a break take a little longer."
                        : "Always ready, and uses more memory") {
                Picker("Memory", selection: $settings.cleanupMemoryMode) {
                    Text("Save memory").tag(CleanupMemoryMode.memorySaver)
                    Text("Fastest").tag(CleanupMemoryMode.responsive)
                }
                .labelsHidden().pickerStyle(.menu).scaledMenu().fixedSize()
            }
            if models.largeModelAvailable {
                Divider()
                SettingsRow(title: "Size", detail: settings.polisherTier == .x1Pro
                            ? "Understands more, uses more memory and takes a little longer"
                            : "Quick, and light on memory") {
                    Picker("Size", selection: $settings.polisherTier) {
                        Text("Small").tag(PolisherTier.x1)
                        Text("Large").tag(PolisherTier.x1Pro)
                    }
                    .labelsHidden().pickerStyle(.menu).scaledMenu().fixedSize()
                }
            }
            Divider()
            SettingsSides {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Files").textSize(13.5)
                    Text(verbatim: models.state.text(totalBytes: models.totalBytes))
                        .textSize(12.5).foregroundStyle(isFailed ? SettingsStyle.warning : SettingsStyle.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } control: {
                if models.isReady {
                    Button("Download again") { confirms = .downloadAgain }.buttonStyle(.settingsText)
                    Button("Remove") { confirms = .remove }.buttonStyle(.settingsText)
                        .accessibilityLabel("Remove OLIV X1 from this Mac")
                } else {
                    ModelNextStepButton(models: models)
                }
            }
            if case .downloading(let received, let total) = models.state {
                ProgressView(value: Double(received), total: Double(max(total, received, 1))).accessibilityLabel("Download")
            }
            if models.offersOldModelRemoval {
                Divider()
                SettingsRow(title: "Files of older versions",
                            detail: "\(ModelStoreState.size(models.oldModelsBytes)) that OLIV no longer uses") {
                    Button("Remove") { confirms = .removeOld }.buttonStyle(.settingsText)
                        .accessibilityLabel("Remove the files of older versions")
                }
            }
        }
        .onAppear { models.refresh() }
        .confirmationDialog(confirms?.question ?? "Remove", isPresented: Binding(get: { confirms != nil }, set: { if !$0 { confirms = nil } }),
                            presenting: confirms) { confirmation in
            switch confirmation {
            case .remove: Button("Remove", role: .destructive) { models.removeModel() }
            case .downloadAgain:
                Button("Download again") {
                    models.removeModel()
                    models.startDownload()
                }
            case .removeOld: Button("Remove", role: .destructive) { models.removeOldModels() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            let size = ModelStoreState.gigabytes(models.totalBytes)
            switch confirmation {
            case .remove: Text("This frees \(size) GB. OLIV can’t type without it, unless it runs on a server.")
            case .downloadAgain: Text("OLIV can’t type until \(size) GB have been downloaded.")
            case .removeOld:
                Text("This frees \(ModelStoreState.size(models.oldModelsBytes)) and removes only what OLIV 0.2 and earlier used. OLIV X1, your words and your settings stay.")
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = models.state { return true }
        return false
    }
}

private struct HelpCard: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var coordinator: AppDelegate
    @State private var copied = false

    var body: some View {
        SettingsCard(title: "Help") {
            SettingsRow(title: "Report a wrong text", detail: appState.transcripts.entries.isEmpty
                        ? "Say something first, then pick it here"
                        : "Pick the text. You see everything before it goes out.") {
                Menu {
                    ForEach(appState.transcripts.entries) { entry in
                        Button { coordinator.reportTranscript(entry) } label: { Text(verbatim: entry.preview) }
                    }
                } label: { Text("Choose a text").textSize(12.5, .semibold) }
                    .menuStyle(.button).buttonStyle(.settingsText).menuIndicator(.hidden).fixedSize()
                    .disabled(appState.transcripts.entries.isEmpty)
            }
            Divider()
            SettingsRow(title: "Details for support", detail: "Version and settings, without your texts or words") {
                Button(copied ? "Copied" : "Copy") {
                    coordinator.copyDiagnostics()
                    copied = true
                }
                .buttonStyle(.settingsText)
                .task(id: copied) {
                    guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
                    copied = false
                }
            }
            Divider()
            SettingsRow(title: "Version \(version)") {
                if let licences {
                    Button("Licences") { NSWorkspace.shared.open(licences) }.buttonStyle(.settingsText)
                }
                Button("Check for Updates…") { coordinator.checkForUpdates() }.buttonStyle(.settingsText)
                    .disabled(!coordinator.canCheckForUpdates)
            }
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// The folder of licence texts inside the app.
    private var licences: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("oliv-runtime/licenses", isDirectory: true),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
