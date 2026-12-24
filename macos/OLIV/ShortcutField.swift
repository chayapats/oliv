// The keys OLIV listens for, as every page shows and changes them: key caps
// with names in the user's language, and one "Change" menu with the usual keys
// and "Press other keys…".

import AppKit
import SwiftUI

extension HotkeyKey {
    /// What is printed on the key, and its side of the keyboard. Keys without a
    /// side (Fn, letters, F-keys) read the same in every language.
    var keyCapName: String {
        switch keyCode {
        case 0x3A: return String(localized: "⌥ Left Option")
        case 0x3D: return String(localized: "⌥ Right Option")
        case 0x37: return String(localized: "⌘ Left Command")
        case 0x36: return String(localized: "⌘ Right Command")
        case 0x3B: return String(localized: "⌃ Left Control")
        case 0x3E: return String(localized: "⌃ Right Control")
        case 0x38: return String(localized: "⇧ Left Shift")
        case 0x3C: return String(localized: "⇧ Right Shift")
        case 0x7B: return "←"
        case 0x7C: return "→"
        case 0x7D: return "↓"
        case 0x7E: return "↑"
        default: return displayName
        }
    }
}

extension HotkeyChord {
    /// "⌃ Left Control + ⇧ Left Shift + Z", for text and for VoiceOver.
    var keyCapName: String { keys.map(\.keyCapName).joined(separator: " + ") }

    /// "⌃⇧Z", as menus write it, for the middle of a sentence. A key held alone
    /// keeps its full name: its side matters there.
    var shortName: String {
        guard keys.count > 1 else { return keyCapName }
        return keys.map { $0.isModifier ? $0.keyCapName.prefix(while: { $0 != " " }) : $0.keyCapName[...] }.joined()
    }
}

/// A shortcut drawn as keys.
struct ShortcutKeys: View {
    let chord: HotkeyChord
    @Environment(\.textScale) private var scale

    var body: some View {
        WrappingLine(spacing: 5 * scale, lineSpacing: 5) {
            ForEach(Array(chord.keys.enumerated()), id: \.offset) { index, key in
                if index > 0 {
                    Text(verbatim: "+").textSize(12).foregroundStyle(SettingsStyle.dim).fixedSize()
                }
                Text(verbatim: key.keyCapName)
                    .textSize(12.5, .semibold).lineLimit(1).fixedSize()
                    .padding(.horizontal, 9).padding(.top, 4).padding(.bottom, 5)
                    .background {
                        // The cap sits on its base: a thin border, thicker below.
                        ZStack {
                            RoundedRectangle(cornerRadius: 7).fill(SettingsStyle.keyBorder)
                            RoundedRectangle(cornerRadius: 6).fill(SettingsStyle.surface)
                                .padding(EdgeInsets(top: 1, leading: 1, bottom: 3, trailing: 1))
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: chord.keyCapName))
    }
}

/// Only one field listens for keys at a time, on whichever page it is.
@MainActor
final class ShortcutCapture: ObservableObject {
    static let shared = ShortcutCapture()

    @Published private(set) var activeField: UUID?
    private var recorder: HotkeyRecorder?

    func start(_ field: UUID, onCapture: @escaping (HotkeyChord) -> Void) {
        recorder?.stop()
        let next = HotkeyRecorder(
            onCapture: { [weak self] chord in self?.finish(field); onCapture(chord) },
            onCancel: { [weak self] in self?.finish(field) })
        recorder = next
        activeField = field
        next.start()
    }

    /// Does nothing when another field has taken over.
    func cancel(_ field: UUID) {
        guard activeField == field else { return }
        recorder?.stop()
        finish(field)
    }

    private func finish(_ field: UUID) {
        guard activeField == field else { return }
        recorder = nil
        activeField = nil
    }
}

/// A row that shows a shortcut and changes it.
struct ShortcutField: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey? = nil
    let chord: HotkeyChord?
    /// The keys offered by name; anything else is pressed.
    var presets: [HotkeyChord] = ShortcutField.singleKeys
    /// The row may be left without a key.
    var allowsNone = false
    let onChange: (HotkeyChord?) -> Void

    @ObservedObject private var capture = ShortcutCapture.shared
    @State private var id = UUID()

    /// Keys most people never use alone, the default first.
    static let singleKeys = [HotkeyKey.rightOption, .rightCommand, .leftOption, .rightControl].map(HotkeyChord.init(key:))

    private var isCapturing: Bool { capture.activeField == id }

    var body: some View {
        SettingsSides { label } control: { control }
        .onDisappear { capture.cancel(id) }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).textSize(13.5).fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail).textSize(12.5).foregroundStyle(SettingsStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var control: some View {
        HStack(spacing: 14) {
            if isCapturing {
                Text("Press the keys, then let go").textSize(12.5, .medium)
                    .foregroundStyle(SettingsStyle.accent).fixedSize()
                Button("Cancel") { capture.cancel(id) }.buttonStyle(.settingsText)
            } else {
                if let chord {
                    ShortcutKeys(chord: chord)
                } else {
                    Text("No key").textSize(12.5).foregroundStyle(SettingsStyle.dim)
                }
                changeMenu
            }
        }
    }

    private var changeMenu: some View {
        Menu {
            ForEach(presets) { preset in
                Button { onChange(preset) } label: {
                    if preset == chord {
                        Label { Text(verbatim: preset.keyCapName) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: preset.keyCapName)
                    }
                }
            }
            Divider()
            Button("Press other keys…") { capture.start(id) { onChange($0) } }
            if allowsNone, chord != nil {
                Button("No key") { onChange(nil) }
            }
        } label: {
            Text(chord == nil ? "Choose a key" : "Change").textSize(12.5, .semibold)
        }
        .menuStyle(.button).buttonStyle(.settingsText).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(Text("Change the key for: \(Text(title))"))
    }
}
