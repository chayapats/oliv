// One permission at a time, for someone who has never opened System Settings: a
// small picture of what to press, one sentence, one button, and a word that
// OLIV is watching. The first run and Home both use it.

import AppKit
import SwiftUI

/// What the user has to do now.
enum PermissionHelp: Equatable {
    /// Our button makes macOS ask, in a box of its own.
    case box
    /// The switch beside OLIV in System Settings.
    case toggle

    init(_ kind: PermissionKind, status: PermissionStatus, asked: Bool) {
        // The microphone's box has the answer in it. The other two boxes only
        // lead to System Settings, and come once.
        self = (kind == .microphone ? status == .denied : asked) ? .toggle : .box
    }

    /// OLIV's own button.
    var button: String {
        self == .box ? String(localized: "Allow", comment: "Button: give a macOS permission")
                     : String(localized: "Open System Settings")
    }

    /// The button to press in macOS's box, as it is written on this Mac.
    static func buttonInBox(_ kind: PermissionKind) -> String {
        AppLanguage.ofMacOS.text(kind == .microphone ? "Allow" : "Open System Settings")
    }

    func text(_ kind: PermissionKind) -> String {
        switch self {
        case .box:
            return String(localized: "A small box will pop up. Press “\(Self.buttonInBox(kind))”.",
                          comment: "%@ is the button in the box macOS shows")
        case .toggle:
            return String(localized: "Under “\(kind.titleInSettings())”, turn on the switch beside OLIV.",
                          comment: "%@ is the name of the list in System Settings, such as Accessibility")
        }
    }

    /// What else macOS may show, so that it does not come as a surprise.
    func note(_ kind: PermissionKind) -> String? {
        switch (self, kind) {
        case (.toggle, .accessibility): return String(localized: "Your Mac may ask for your password.")
        case (.toggle, .inputMonitoring):
            return String(localized: "If your Mac offers “\(SettingsNames.quitAndReopen)”, that’s fine. You’ll come right back here.",
                          comment: "%@ is a button of macOS")
        default: return nil
        }
    }
}

// MARK: - The rows

/// `kinds` one at a time: what is done, the one to do now, what comes later.
/// The one to do now has all that is needed for it inside.
struct PermissionList: View {
    let kinds: [PermissionKind]
    @EnvironmentObject private var permissions: PermissionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                PermissionRow(kind: kind, number: kinds.count > 1 ? index + 1 : nil,
                              status: permissions.status(for: kind), isNow: permissions.next == kind)
            }
        }
    }
}

private struct PermissionRow: View {
    let kind: PermissionKind
    /// nil when there is nothing to count.
    let number: Int?
    let status: PermissionStatus
    let isNow: Bool
    @Environment(\.tightPage) private var tight

    var body: some View {
        if isNow {
            VStack(alignment: .leading, spacing: 10) {
                line
                PermissionGuide(kind: kind)
            }
            .padding(12)
            .background(WindowStyle.field, in: RoundedRectangle(cornerRadius: SettingsStyle.boxCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: SettingsStyle.boxCorner, style: .continuous)
                .strokeBorder(WindowStyle.fieldBorder, lineWidth: 1.5))
            .padding(.vertical, 3)
            .padding(.bottom, 6)
            .id(PermissionScroll<EmptyView>.now)
        } else {
            line.padding(.horizontal, 12).padding(.vertical, 4)
        }
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol)
                .textSize(16)
                .foregroundStyle(status.isGranted ? WindowStyle.button : isNow ? SettingsStyle.accent : WindowStyle.dim)
            Text(verbatim: kind.why)
                .textSize(13.5, isNow ? .semibold : .regular)
                .foregroundStyle(isNow ? WindowStyle.ink : WindowStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The box around it says so too.
            if !(isNow && tight) { mark.textSize(12, .semibold).fixedSize() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isNow ? .isHeader : [])
    }

    private var symbol: String {
        if status.isGranted { return "checkmark.circle.fill" }
        if let number { return "\(number).circle\(isNow ? ".fill" : "")" }
        return kind.symbol
    }

    private var mark: Text {
        if status.isGranted { return Text("Allowed", comment: "First run: this permission is given").foregroundStyle(SettingsStyle.accent) }
        return isNow ? Text("Now", comment: "First run: this permission is the one to give now").foregroundStyle(SettingsStyle.accent)
                     : Text("Later", comment: "First run: this permission comes after the others").foregroundStyle(WindowStyle.dim)
    }
}

private extension PermissionKind {
    var symbol: String {
        switch self {
        case .microphone: return "mic.fill"
        case .accessibility: return "character.cursor.ibeam"
        case .inputMonitoring: return "keyboard.fill"
        }
    }
}

/// Scrolls as far as it takes to see the permission to give now, and no further.
struct PermissionScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @EnvironmentObject private var permissions: PermissionsModel
    static var now: String { "permission to give now" }

    private struct Moment: Equatable {
        let next: PermissionKind?
        let asked: Set<PermissionKind>
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(content: content)
                .onChange(of: Moment(next: permissions.next, asked: permissions.asked), initial: true) { _, moment in
                    guard moment.next != nil else { return }
                    // After the page has its new height.
                    DispatchQueue.main.async { scroll.scrollTo(Self.now) }
                }
        }
    }
}

/// The picture, the sentence and the button for `kind`.
struct PermissionGuide: View {
    let kind: PermissionKind
    @EnvironmentObject private var permissions: PermissionsModel

    private var asked: Bool { permissions.asked.contains(kind) }
    private var help: PermissionHelp { PermissionHelp(kind, status: permissions.status(for: kind), asked: asked) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PermissionPicture(kind: kind, help: help).id([kind.rawValue, "\(help)"])
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: help.text(kind)).textSize(13)
                if let note = help.note(kind) { Text(verbatim: note).textSize(12).foregroundStyle(WindowStyle.dim) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Button { permissions.ask(for: kind) } label: { Text(verbatim: help.button) }
                .buttonStyle(MainButtonStyle(wide: true))
                .keyboardShortcut(.defaultAction)
            if asked {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "eyes").textSize(12)
                    Text("OLIV is watching. This page goes on by itself.")
                        .textSize(12.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(SettingsStyle.accent)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Everything is given: OLIV opens itself again, and says so first.
struct ReopeningNote: View {
    @EnvironmentObject private var coordinator: AppDelegate

    static var title: String { String(localized: "All set! OLIV opens again in a moment") }
    static var why: String {
        String(localized: "Your Mac lets OLIV use what you allowed only after a fresh start. You’ll be right back here.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: Self.why)
                .textSize(13.5)
                .foregroundStyle(WindowStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("If your Mac asks first, “\(SettingsNames.quitAndReopen)” is fine too.")
                .textSize(13.5)
                .foregroundStyle(WindowStyle.dim)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open OLIV again") { coordinator.reopenNow() }
                .buttonStyle(MainButtonStyle())
                .keyboardShortcut(.defaultAction)
                .padding(.top, 4)
        }
    }
}

// MARK: - The picture

/// What will be on the screen, much simplified: only the thing to press is
/// written out. The pointer goes there once, then everything is still.
struct PermissionPicture: View {
    let kind: PermissionKind
    let help: PermissionHelp

    @State private var done = false
    @Environment(\.stillPictures) private var still
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.textScale) private var textScale

    @Environment(\.tightPage) private var tight

    /// Grows with the text where there is room for it.
    private var scale: CGFloat { tight ? 1 : 1 + (textScale - 1) * 0.6 }
    private var isDone: Bool { done || still || reduceMotion }

    var body: some View {
        Group {
            if help == .box { box } else { list }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, tight ? 8 : 12)
        .background(WindowStyle.selected.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task {
            guard !still, !reduceMotion else { return }
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            withAnimation(.spring(duration: 0.55, bounce: 0.15)) { done = true }
        }
        .accessibilityHidden(true)
    }

    /// What nobody has to read here.
    private static let pale = WindowStyle.dim.opacity(0.28)

    private var icon: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
    }

    private var paper: some View {
        RoundedRectangle(cornerRadius: 12 * scale, style: .continuous).fill(WindowStyle.paper)
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
    }

    private func line(_ width: CGFloat) -> some View {
        Capsule().fill(Self.pale).frame(width: width * scale, height: 5 * scale)
    }

    /// macOS asks: OLIV's icon, two lines nobody has to read here, two buttons.
    private var box: some View {
        VStack(spacing: 10 * scale) {
            HStack(spacing: 9 * scale) {
                icon.frame(width: 30 * scale, height: 30 * scale)
                VStack(alignment: .leading, spacing: 6 * scale) { line(150); line(100) }
                Spacer(minLength: 0)
            }
            HStack(spacing: 7 * scale) {
                Capsule().fill(Self.pale).frame(width: 52 * scale, height: 21 * scale)
                Text(verbatim: PermissionHelp.buttonInBox(kind))
                    .font(.system(size: 11 * scale, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10 * scale)
                    .frame(maxWidth: .infinity)
                    .frame(height: 21 * scale)
                    .background(Color(nsColor: .controlAccentColor), in: Capsule())
                    .overlay(alignment: .bottomTrailing) { pointer.offset(x: isDone ? 8 : 40, y: isDone ? 12 : 26) }
            }
        }
        .padding(11 * scale)
        .frame(width: 236 * scale)
        .background { paper }
    }

    /// The list in System Settings, with the switch that turns on.
    private var list: some View {
        VStack(alignment: .leading, spacing: 7 * scale) {
            HStack(spacing: 5 * scale) {
                Image(systemName: "chevron.left").font(.system(size: 9 * scale, weight: .semibold)).foregroundStyle(WindowStyle.dim)
                Text(verbatim: kind.titleInSettings())
                    .font(.system(size: 11 * scale, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            HStack(spacing: 7 * scale) {
                icon.frame(width: 24 * scale, height: 24 * scale)
                Text(verbatim: "OLIV").font(.system(size: 12.5 * scale, weight: .medium))
                Spacer(minLength: 0)
                toggle.overlay(alignment: .bottomTrailing) { pointer.offset(x: isDone ? 9 : 34, y: isDone ? 12 : 26) }
            }
            .padding(.horizontal, 9 * scale).padding(.vertical, 6 * scale)
            .background(Self.pale.opacity(0.4), in: RoundedRectangle(cornerRadius: 8 * scale, style: .continuous))
        }
        .padding(10 * scale)
        .frame(width: 252 * scale)
        .background { paper }
    }

    private var toggle: some View {
        Capsule()
            .fill(isDone ? AnyShapeStyle(Color(nsColor: .controlAccentColor)) : AnyShapeStyle(WindowStyle.dim.opacity(0.45)))
            .frame(width: 32 * scale, height: 18 * scale)
            .overlay(alignment: isDone ? .trailing : .leading) {
                Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(2 * scale)
            }
    }

    private var pointer: some View {
        Image(systemName: "cursorarrow")
            .font(.system(size: 17 * scale, weight: .semibold))
            .foregroundStyle(.black)
            .background { Image(systemName: "cursorarrow").font(.system(size: 21 * scale, weight: .black)).foregroundStyle(.white) }
    }
}
