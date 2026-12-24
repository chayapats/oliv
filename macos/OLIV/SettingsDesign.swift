import AppKit
import SwiftUI

/// The pieces every page of the OLIV window is made of: a quiet canvas, white
/// boxes with thin lines, one green for what can be pressed.
enum SettingsStyle {
    static let accent = adaptive(light: 0x526E29, dark: 0xA8C266)
    static let canvas = adaptive(light: 0xF7F8F4, dark: 0x1B1C1A)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x262825)
    /// Text that explains. Darker than `.secondary`, which is hard to read in Thai at this size.
    static let dim = adaptive(light: 0x63685A, dark: 0xABB0A2)
    static let border = adaptive(light: 0xE3E6DC, dark: 0x3A3D37)
    /// Around a field the page is about.
    static let fieldBorder = adaptive(light: 0xA9BD7C, dark: 0x66783F)
    static let keyBorder = adaptive(light: 0xC9CDBF, dark: 0x50544B)
    static let warning = adaptive(light: 0x9A5B12, dark: 0xF0B467)

    static let boxCorner: CGFloat = 14
    static let noteCorner: CGFloat = 11

    private static func adaptive(light: Int, dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            color(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
    }
}

private struct TightPageKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Large text in a small window: things that sit side by side go below each
    /// other. Set by the window for its pages.
    var tightPage: Bool {
        get { self[TightPageKey.self] }
        set { self[TightPageKey.self] = newValue }
    }
}

/// A page's scrolling content, on the canvas.
struct SettingsPane<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22, content: content)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 28)
        }
        .background(SettingsStyle.canvas)
        .tint(SettingsStyle.accent)
    }
}

/// Words on the left and what to press on the right, or below when they don't
/// fit beside each other.
struct SettingsSides<Words: View, Control: View>: View {
    @ViewBuilder var words: () -> Words
    @ViewBuilder var control: () -> Control
    @Environment(\.textScale) private var scale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                words().frame(minWidth: 150 * scale, idealWidth: 150 * scale, maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 16, content: control)
            }
            VStack(alignment: .leading, spacing: 9) {
                words()
                HStack(spacing: 16, content: control)
            }
        }
    }
}

extension View {
    /// A menu of choices the system draws: it knows a few sizes, not every one.
    func scaledMenu() -> some View { modifier(ScaledMenu()) }
}

private struct ScaledMenu: ViewModifier {
    @Environment(\.textScale) private var scale

    func body(content: Content) -> some View {
        content.textSize(13).controlSize(scale >= 1.3 ? .large : .regular)
    }
}

/// The olive, a page's name and what it is for, with room for one control on the right.
struct SettingsPageHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let mascot: Mascot.Mood
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            Mascot(mood: mascot, height: Mascot.small)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).textSize(21, .bold)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).textSize(13).foregroundStyle(SettingsStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing()
        }
    }
}

extension SettingsPageHeader where Trailing == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey, mascot: Mascot.Mood) {
        self.init(title: title, subtitle: subtitle, mascot: mascot) { EmptyView() }
    }
}

/// The white box: rows in it are separated by `Divider()`.
struct SettingsBox<Content: View>: View {
    var highlighted = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(SettingsStyle.surface, in: RoundedRectangle(cornerRadius: SettingsStyle.boxCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: SettingsStyle.boxCorner, style: .continuous)
                .strokeBorder(highlighted ? SettingsStyle.fieldBorder : SettingsStyle.border,
                              lineWidth: highlighted ? 1.5 : 1))
    }
}

// Titles, details and badges take LocalizedStringKey so the literals every page
// passes are extracted into Localizable.xcstrings and shown in the user's language.

/// A named box.
struct SettingsCard<Content: View>: View {
    let title: LocalizedStringKey
    var icon: String? = nil
    var subtitle: LocalizedStringKey? = nil
    /// Draws attention (e.g. suggestions waiting for the user).
    var highlighted = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let icon {
                        Image(systemName: icon).textSize(12, .semibold)
                            .foregroundStyle(SettingsStyle.accent).accessibilityHidden(true)
                    }
                    Text(title).textSize(13.5, .semibold)
                        .accessibilityAddTraits(.isHeader)
                }
                if let subtitle {
                    Text(subtitle).textSize(12.5).foregroundStyle(SettingsStyle.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 2)
            SettingsBox(highlighted: highlighted, content: content)
        }
    }
}

/// A row: what it is on the left, the control on the right.
struct SettingsRow<Control: View>: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey? = nil
    @ViewBuilder var control: () -> Control

    var body: some View {
        SettingsSides {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).textSize(13.5)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).textSize(12.5).foregroundStyle(SettingsStyle.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } control: { control() }
    }
}

struct SettingsToggle: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey? = nil
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        SettingsRow(title: title, detail: detail) {
            Toggle(title, isOn: $isOn)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(title)
                .accessibilityHint(detail.map { Text($0) } ?? Text(verbatim: ""))
        }
        .opacity(isEnabled ? 1 : 0.55)
    }
}

struct SettingsNotice: View {
    let text: Text
    var icon = "info.circle"
    var warning = false

    /// A literal: looked up in Localizable.xcstrings.
    init(text: LocalizedStringKey, icon: String = "info.circle", warning: Bool = false) {
        self.init(text: Text(text), icon: icon, warning: warning)
    }

    /// Text that is already in the user's language (an error message, a status).
    @_disfavoredOverload
    init<S: StringProtocol>(text: S, icon: String = "info.circle", warning: Bool = false) {
        self.init(text: Text(text), icon: icon, warning: warning)
    }

    private init(text: Text, icon: String, warning: Bool) {
        self.text = text
        self.icon = icon
        self.warning = warning
    }

    private var tint: Color { warning ? SettingsStyle.warning : SettingsStyle.accent }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: icon).textSize(12.5, .medium).foregroundStyle(tint)
                .accessibilityHidden(true)
            text.textSize(12.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: SettingsStyle.noteCorner, style: .continuous))
    }
}

struct SettingsBadge: View {
    let text: LocalizedStringKey
    var active = false

    var body: some View {
        Text(text).textSize(11, .semibold)
            .foregroundStyle(active ? SettingsStyle.accent : SettingsStyle.dim)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(active ? SettingsStyle.accent.opacity(0.12) : Color.primary.opacity(0.06),
                        in: Capsule())
            .fixedSize()
    }
}

/// A line that opens to show more. The whole line can be pressed.
struct SettingsDisclosure<Content: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    @Binding var isExpanded: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.right").textSize(11, .bold)
                        .foregroundStyle(SettingsStyle.accent)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).textSize(13.5, .semibold)
                        if let subtitle {
                            Text(subtitle).textSize(12.5).foregroundStyle(SettingsStyle.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 2).padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? Text("Open") : Text("Closed"))
            if isExpanded { content() }
        }
    }
}

/// The one thing to press in a box.
struct SettingsPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textSize(13, .semibold).lineLimit(1).fixedSize()
            .foregroundStyle(isEnabled ? .white : SettingsStyle.dim)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(isEnabled ? WindowStyle.button : Color.primary.opacity(0.08),
                        in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}

/// A word to press, for what a row can do.
struct SettingsTextButtonStyle: ButtonStyle {
    /// For a sentence to press, which may need two lines.
    var wraps = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textSize(12.5, .semibold).lineLimit(wraps ? nil : 1).multilineTextAlignment(.leading)
            .fixedSize(horizontal: !wraps, vertical: true)
            .foregroundStyle(isEnabled ? SettingsStyle.accent : SettingsStyle.dim)
            .padding(.vertical, 4)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == SettingsPrimaryButtonStyle {
    static var settingsPrimary: SettingsPrimaryButtonStyle { .init() }
}

extension ButtonStyle where Self == SettingsTextButtonStyle {
    static var settingsText: SettingsTextButtonStyle { .init() }
    static func settingsText(wraps: Bool) -> SettingsTextButtonStyle { .init(wraps: wraps) }
}
