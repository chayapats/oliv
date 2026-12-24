// The one text field of the window. Use it for anything people may write in
// Thai: it wraps and grows instead of cutting text off, and it draws every
// mark whole.
//
// SwiftUI's own TextField does not. While it has the cursor, the text is drawn
// by AppKit's field editor in a box exactly as high as its lines, measured for
// Latin letters. A tone mark above an upper vowel (เดี๋ยว, พรุ่งนี้) reaches 2 pt
// over that box and the feet of ฐ and ญ go below it, so both were cut. Line
// spacing and looser leading don't change the box, and TextEditor cuts the top
// the same way. Here the margin around the text is part of the text view, so
// the marks have somewhere to go.

import AppKit
import SwiftUI

struct OLIVTextField: View {
    /// Look and size: the big field to speak into, or one among other controls.
    enum Style {
        case large, compact

        var inset: NSSize { self == .large ? NSSize(width: 14, height: 12) : NSSize(width: 9, height: 7) }
        var radius: CGFloat { self == .large ? 13 : 9 }
    }

    /// What the field is for, read by VoiceOver.
    let label: String
    @Binding var text: String
    var prompt = ""
    var style = Style.compact
    var fill = WindowStyle.field
    var border = WindowStyle.fieldBorder
    /// A symbol in front of the text ("magnifyingglass").
    var icon: String?
    var fontSize: CGFloat = 13.5
    var minLines = 1
    /// How tall it grows before it scrolls.
    var maxLines = 6
    /// For a word or an address: a pasted line break becomes a space.
    var singleLine = false
    var clearButton = false
    /// Puts the cursor here when the field appears and when its window comes back.
    var focusAtOnce = false
    /// For a page that moves the cursor between fields: true while it is here.
    /// `@FocusState` does not reach the text view; see `Binding.isFocused`.
    var focus: Binding<Bool>?
    /// Return. Without it Return starts a new line, or does nothing when `singleLine`.
    var onSubmit: (() -> Void)?
    /// Escape.
    var onCancel: (() -> Void)?

    @State private var focused = false
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let icon {
                Image(systemName: icon).textSize(fontSize - 1).foregroundStyle(WindowStyle.dim)
                    .frame(height: 17 * scale)
                    .padding(.top, style.inset.height).padding(.leading, style.inset.width).padding(.trailing, -3)
                    .accessibilityHidden(true)
            }
            GrowingTextView(field: self, font: .systemFont(ofSize: fontSize * scale), focused: $focused)
            if clearButton, !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").textSize(13).foregroundStyle(WindowStyle.dim)
                }
                .buttonStyle(.plain)
                .padding(.top, style.inset.height).padding(.trailing, style.inset.width)
                .accessibilityLabel("Clear")
                .help("Clear")
            }
        }
        .fieldFrame(style, fill: fill, border: focused ? SettingsStyle.accent : border)
    }
}

/// The same field for a key or password. What is typed shows as dots, which need
/// no room for marks; the prompt does, so it is drawn beside the system's field.
struct OLIVSecureField: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    var border = WindowStyle.fieldBorder
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(verbatim: prompt).foregroundStyle(WindowStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            SecureField(text: $text, prompt: Text(verbatim: "")) { Text(verbatim: label) }
                .labelsHidden().textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(onSubmit)
                .accessibilityHint(Text(verbatim: prompt))
        }
        .textSize(13.5)
        .padding(.horizontal, OLIVTextField.Style.compact.inset.width)
        .padding(.vertical, OLIVTextField.Style.compact.inset.height)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .fieldFrame(.compact, fill: WindowStyle.field, border: focused ? SettingsStyle.accent : border)
    }
}

private extension View {
    func fieldFrame(_ style: OLIVTextField.Style, fill: Color, border: Color) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: style.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: style.radius, style: .continuous)
                .strokeBorder(border, lineWidth: 1.5)
                .allowsHitTesting(false))
    }
}

extension Binding {
    /// Whether an optional "which field" is `field`, for `OLIVTextField.focus`.
    func isFocused<Field: Equatable>(_ field: Field) -> Binding<Bool> where Value == Field? {
        Binding<Bool>(get: { wrappedValue == field },
                      set: { here in
                          if here { wrappedValue = field } else if wrappedValue == field { wrappedValue = nil }
                      })
    }
}

private struct GrowingTextView: NSViewRepresentable {
    let field: OLIVTextField
    let font: NSFont
    @Binding var focused: Bool

    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FieldScrollView {
        let view = FieldTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.focusChanged = { [weak coordinator = context.coordinator] in coordinator?.focusChanged($0) }
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        // What was dictated stays as it is.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)

        let scroll = FieldScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        return scroll
    }

    func updateNSView(_ scroll: FieldScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? FieldTextView else { return }
        view.font = font
        view.textColor = NSColor(WindowStyle.ink)
        view.insertionPointColor = NSColor(SettingsStyle.accent)
        view.textContainerInset = field.style.inset
        view.prompt = field.prompt
        view.focusAtOnce = field.focusAtOnce
        let wanted = field.focus?.wrappedValue == true
        if wanted, !context.coordinator.wasWanted { view.requestFocus() }
        context.coordinator.wasWanted = wanted
        view.isEditable = enabled
        view.isSelectable = enabled
        view.setAccessibilityLabel(field.label)
        view.setAccessibilityPlaceholderValue(field.prompt)
        // Never while an input method is composing: it would lose its place.
        if view.string != field.text, !view.hasMarkedText() {
            view.string = field.text
            view.setSelectedRange(NSRange(location: (field.text as NSString).length, length: 0))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FieldScrollView, context: Context) -> CGSize? {
        let width = proposal.width.map { $0.isFinite ? $0 : 400 } ?? 200
        return CGSize(width: width, height: height(width: width))
    }

    /// The text's height, or the prompt's, and the margin.
    private func height(width: CGFloat) -> CGFloat {
        let inset = field.style.inset
        let room = max(1, width - 2 * inset.width)
        let line = Self.measure("Ag", font: font, width: .greatestFiniteMagnitude)
        let text = field.text.isEmpty ? FieldTextView.promptHeight(field.prompt, font: font, width: room)
                                      : Self.measure(field.text, font: font, width: room)
        return ceil(min(max(text, line * CGFloat(field.minLines)), line * CGFloat(field.maxLines)) + 2 * inset.height)
    }

    private static func measure(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).height
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: GrowingTextView
        /// The page's last word on whether the cursor belongs here.
        var wasWanted = false

        init(_ parent: GrowingTextView) { self.parent = parent }

        func focusChanged(_ focused: Bool) {
            // Focus can move while SwiftUI is updating its views.
            DispatchQueue.main.async {
                self.parent.focused = focused
                if let focus = self.parent.field.focus, focus.wrappedValue != focused {
                    self.wasWanted = focused
                    focus.wrappedValue = focused
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.field.text = view.string
        }

        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString new: String?) -> Bool {
            guard parent.field.singleLine, let new, new.rangeOfCharacter(from: .newlines) != nil else { return true }
            let words = new.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
            view.insertText(words, replacementRange: range)
            return false
        }

        func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                if let submit = parent.field.onSubmit { submit(); return true }
                return parent.field.singleLine
            case #selector(NSResponder.insertTab(_:)):
                view.window?.selectNextKeyView(nil)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                view.window?.selectPreviousKeyView(nil)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                // Also without `onCancel`: the text view would offer to complete the word.
                parent.field.onCancel?()
                return true
            default:
                return false
            }
        }
    }
}

final class FieldTextView: NSTextView {
    var focusChanged: (Bool) -> Void = { _ in }
    var prompt = "" { didSet { if prompt != oldValue { needsDisplay = true } } }
    var focusAtOnce = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowCameBack),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        // After SwiftUI has set the field up and chosen its own first field.
        if focusAtOnce || waitsForWindow { requestFocus() }
    }

    private var waitsForWindow = false

    func requestFocus() {
        waitsForWindow = window == nil
        DispatchQueue.main.async { [weak self] in
            guard let self, isEditable, window?.firstResponder !== self else { return }
            window?.makeFirstResponder(self)
        }
    }

    /// Someone who was typing in another field stays there.
    @objc private func windowCameBack() {
        if focusAtOnce, !(window?.firstResponder is NSTextView) { requestFocus() }
    }

    override func becomeFirstResponder() -> Bool {
        let done = super.becomeFirstResponder()
        if done { focusChanged(true) }
        return done
    }

    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done { focusChanged(false) }
        return done
    }

    // MARK: Editing keys

    // Usually the Edit menu's work. A dictation arrives as ⌘V, also in OLIV's
    // own window, and must not depend on which menus a menu-bar app has.

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, let command = Self.command(for: event) {
            return NSApp.sendAction(command, to: self, from: nil)
        }
        return super.performKeyEquivalent(with: event)
    }

    static func command(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // The letter on a Latin layout, the place of the key on a Thai one.
        let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let letter = typed.first?.isASCII == true ? typed : [0: "a", 6: "z", 7: "x", 8: "c", 9: "v"][event.keyCode]
        switch (letter, modifiers) {
        case ("v", .command): return #selector(NSText.paste(_:))
        case ("c", .command): return #selector(NSText.copy(_:))
        case ("x", .command): return #selector(NSText.cut(_:))
        case ("a", .command): return #selector(NSResponder.selectAll(_:))
        case ("z", .command): return #selector(FieldTextView.undo(_:))
        case ("z", [.command, .shift]): return #selector(FieldTextView.redo(_:))
        default: return nil
        }
    }

    @objc func undo(_ sender: Any?) { undoManager?.undo() }
    @objc func redo(_ sender: Any?) { undoManager?.redo() }

    // MARK: The prompt, drawn here because it may need several lines

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !prompt.isEmpty, let font else { return }
        let room = bounds.insetBy(dx: textContainerInset.width, dy: textContainerInset.height)
        (prompt as NSString).draw(with: room, options: Self.promptOptions,
                                  attributes: [.font: font, .foregroundColor: NSColor(WindowStyle.dim)])
    }

    private static let promptOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func promptHeight(_ prompt: String, font: NSFont, width: CGFloat) -> CGFloat {
        guard !prompt.isEmpty else { return 0 }
        return (prompt as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                 options: promptOptions, attributes: [.font: font]).height
    }
}

/// Lets the page scroll when the pointer is over a field that has nothing to scroll.
final class FieldScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if let text = documentView, text.frame.height > contentView.bounds.height + 1 {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}
