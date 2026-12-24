// "Voice commands": what the voice can do besides dictating. Each card
// has its own switch, its key and an example of what comes out.

import SwiftUI

struct VoicePage: View {
    @Environment(\.tightPage) private var tight
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var voice: VoiceEditSettings
    @EnvironmentObject private var models: ModelStore

    /// The keys as the controller resolves them, to say which one can't work.
    private var bindings: ShortcutBindings {
        VoiceEditPolicy.bindings(voice.configuration, pushToTalk: settings.activeChords, undo: settings.undoHotkeyChord)
    }

    var body: some View {
        SettingsPane {
            SettingsPageHeader(title: "Voice commands",
                               subtitle: "Two more things your voice can do. Switch on what you like.", mascot: .laugh)
            // Said on the server, but translated here.
            if settings.place == .server {
                SettingsNotice(text: "Your voice goes to your server. Typing English needs OLIV X1 on this Mac too. New lines by voice don’t work with a server.",
                               icon: "server.rack")
            }
            if !models.isReady {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("These need OLIV X1 on this Mac").textSize(13.5, .semibold)
                        Text(verbatim: models.state.text(totalBytes: models.totalBytes))
                            .textSize(12.5).foregroundStyle(SettingsStyle.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    ModelNextStepButton(models: models)
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(SettingsStyle.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: SettingsStyle.noteCorner, style: .continuous))
            }
            englishCard
            layoutCard
        }
    }

    // MARK: Thai in, English out

    private var englishCard: some View {
        VoiceCard(title: "Speak Thai, type English", subtitle: "Hold this key instead of your usual one.",
                  isOn: Binding(get: { voice.translateWithSecondary }, set: { voice.setTranslation($0, in: settings) })) {
            VoiceExample(said: Text(verbatim: "ขอโทษที่ตอบช้านะครับ เมื่อวานติดประชุมทั้งวัน"),
                         after: Text(verbatim: "Sorry for the late reply; I was in meetings all day yesterday."))
            Divider()
            if !voice.translateWithSecondary {
                fixedKey(settings.hotkeySecondaryChord ?? voice.keyForTranslation(in: settings))
            } else {
                ShortcutField(title: "Key to hold", chord: settings.hotkeySecondaryChord,
                              presets: VoiceEditSettings.secondKeySuggestions + ShortcutField.singleKeys.dropFirst()) { chord in
                    settings.hotkeySecondaryID = chord?.id ?? ""
                }
                if settings.hotkeySecondaryChord == nil {
                    SettingsNotice(text: "Pick a key to hold for English.", icon: "exclamationmark.triangle", warning: true)
                } else if bindings.translationPaused {
                    SettingsNotice(text: "This key already has another job, so OLIV types what you say for now. Pick another key.",
                                   icon: "exclamationmark.triangle", warning: true)
                }
                VoiceDetails(lines: [
                    "Your usual key still types just what you say.",
                    "Want English every time in one app? Go to Settings, “App exceptions”.",
                ])
            }
        }
    }

    // MARK: Lines and paragraphs

    private var layoutCard: some View {
        VoiceCard(title: "New lines by voice", subtitle: "Just say it mid-sentence, while you hold your usual key.",
                  isOn: $settings.formatCommands) {
            VStack(alignment: .leading, spacing: 7) {
                phrase("ขึ้นบรรทัดใหม่", "new line", gives: "New line")
                phrase("ย่อหน้าใหม่", "new paragraph", gives: "New paragraph")
                phrase("บุลเล็ตพอยต์", "bullet point", gives: "Bullet")
            }
            VoiceExample(said: Text(verbatim: "สวัสดีครับ ขึ้นบรรทัดใหม่ ขอส่งรายงานตามที่คุยกันไว้ครับ"),
                         after: Text(verbatim: "สวัสดีครับ\nขอส่งรายงานตามที่คุยกันไว้ครับ"))
            Divider()
            fixedKey(settings.hotkeyChord)
        }
    }

    /// The key of a card that doesn't change it.
    @ViewBuilder
    private func fixedKey(_ chord: HotkeyChord?) -> some View {
        if let chord {
            SettingsRow(title: "Key to hold") { ShortcutKeys(chord: chord) }
        }
    }

    /// The words are Thai or English whatever the interface language: OLIV
    /// listens for exactly these.
    private func phrase(_ thai: String, _ english: String, gives result: LocalizedStringKey) -> some View {
        let layout = tight ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            WrappingLine(spacing: 8) {
                Text(verbatim: "“\(thai)”").textSize(13.5, .medium)
                Text("or").textSize(12.5).foregroundStyle(SettingsStyle.dim)
                Text(verbatim: "“\(english)”").textSize(13.5, .medium)
            }
            if !tight { Spacer(minLength: 8) }
            Text(result).textSize(12.5).foregroundStyle(SettingsStyle.dim)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One thing the voice can do: name, switch, and the rest under it.
private struct VoiceCard<Content: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @Binding var isOn: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        SettingsBox(highlighted: isOn) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).textSize(15, .semibold).accessibilityAddTraits(.isHeader)
                    Text(subtitle).textSize(12.5).foregroundStyle(SettingsStyle.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
            }
            content()
        }
    }
}

/// What was said and what OLIV typed.
private struct VoiceExample: View {
    let said: Text
    let after: Text

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
            row("You say", said.fontWeight(.medium).foregroundStyle(SettingsStyle.accent))
            row("You get", after)
        }
        .textSize(13)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsStyle.canvas, in: RoundedRectangle(cornerRadius: SettingsStyle.noteCorner, style: .continuous))
    }

    private func row(_ label: LocalizedStringKey, _ text: Text) -> some View {
        GridRow {
            Text(label).textSize(12).foregroundStyle(SettingsStyle.dim).gridColumnAlignment(.leading)
            text.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct VoiceDetails: View {
    let lines: [LocalizedStringKey]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).textSize(12.5).foregroundStyle(SettingsStyle.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
