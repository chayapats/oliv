// The push-to-talk key the way the window names it: "⌥ Option ขวา", with the
// sign printed on the key and its side in the user's language. A line that
// holds a drawn key and wraps like text goes with it.

import SwiftUI

extension HotkeyKey {
    private enum Side { case left, right }

    private var modifier: (glyph: String, name: String, side: Side)? {
        switch keyCode {
        case 0x3A: return ("⌥", "Option", .left)
        case 0x3D: return ("⌥", "Option", .right)
        case 0x37: return ("⌘", "Command", .left)
        case 0x36: return ("⌘", "Command", .right)
        case 0x3B: return ("⌃", "Control", .left)
        case 0x3E: return ("⌃", "Control", .right)
        case 0x38: return ("⇧", "Shift", .left)
        case 0x3C: return ("⇧", "Shift", .right)
        default: return nil
        }
    }

    private static func sided(_ name: String, _ side: Side) -> String {
        switch side {
        case .left: return String(localized: "Left \(name)", comment: "The left one of two keys; %@ is Option or ⌥")
        case .right: return String(localized: "Right \(name)", comment: "The right one of two keys; %@ is Option or ⌥")
        }
    }

    /// On a key cap: "⌥ Right Option", "F19".
    var capLabel: String {
        guard let modifier else { return displayName }
        return modifier.glyph + " " + Self.sided(modifier.name, modifier.side)
    }

    /// Where there is little room: "Right ⌥".
    var shortLabel: String {
        modifier.map { Self.sided($0.glyph, $0.side) } ?? displayName
    }

    /// Spoken by VoiceOver, without the sign.
    var spokenLabel: String {
        modifier.map { Self.sided($0.name, $0.side) } ?? displayName
    }
}

extension HotkeyChord {
    var shortLabel: String { keys.map(\.shortLabel).joined(separator: " + ") }
    var spokenLabel: String { keys.map(\.spokenLabel).joined(separator: " + ") }
}

/// One key, drawn as a key.
struct KeyCap: View {
    let key: HotkeyKey
    @Environment(\.textScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Text(verbatim: key.capLabel)
            .textSize(13.5, .semibold)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9 * scale)
            .padding(.vertical, 3)
            .background(WindowStyle.field, in: shape)
            .overlay(shape.strokeBorder(WindowStyle.keyBorder))
            // The thicker lower edge of a real key.
            .background(shape.fill(WindowStyle.keyBorder).offset(y: 2))
            .padding(.bottom, 2)
    }
}

/// A sentence with the user's key in it, wrapping between words.
/// `sentence` gets the key's place as an argument and returns the localized
/// text around it.
struct KeyLine: View {
    let chord: HotkeyChord
    let sentence: (String) -> String
    @Environment(\.textScale) private var scale

    private static let place = "\u{FFFC}"

    var body: some View {
        let parts = sentence(Self.place).components(separatedBy: Self.place)
        WrappingLine(spacing: 5 * scale, lineSpacing: 4) {
            words(parts.first ?? "")
            ForEach(Array(chord.keys.enumerated()), id: \.offset) { index, key in
                if index > 0 { Text(verbatim: "+") }
                KeyCap(key: key)
            }
            words(parts.dropFirst().joined(separator: " "))
        }
        .textSize(13.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: sentence(chord.spokenLabel)))
    }

    private func words(_ text: String) -> some View {
        ForEach(Array(Self.pieces(text).enumerated()), id: \.offset) { _, word in
            Text(verbatim: word)
        }
    }

    /// The words a line may break between. A short last word ("let go") stays
    /// with the one before it, never alone on a line.
    static func pieces(_ text: String) -> [String] {
        var words = text.split(separator: " ").map(String.init)
        if words.count > 1, let last = words.last, last.count <= 3 {
            words.removeLast()
            words[words.count - 1] += "\u{00A0}" + last
        }
        return words
    }

    /// Home, and the menu's first line once it has room.
    static func hold(_ chord: HotkeyChord) -> KeyLine {
        KeyLine(chord: chord) { key in
            String(localized: "Hold \(key) while you speak, then let go", comment: "%@ is the push-to-talk key, drawn as a key")
        }
    }

    /// The first sentence of the first run.
    static func holdAndSpeak(_ chord: HotkeyChord) -> KeyLine {
        KeyLine(chord: chord) { key in
            String(localized: "Hold \(key) and speak", comment: "%@ is the push-to-talk key, drawn as a key")
        }
    }
}

/// Lays views out like words: left to right, then the next line, each line
/// centred on its tallest view.
struct WrappingLine: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(of: subviews.map { $0.sizeThatFits(.unspecified) }, width: proposal.width ?? .infinity)
        return CGSize(width: lines.map(\.width).max() ?? 0,
                      height: lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        for line in lines(of: sizes, width: bounds.width) {
            var x = bounds.minX
            for index in line.items {
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - sizes[index].height) / 2),
                                      proposal: .unspecified)
                x += sizes[index].width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func lines(of sizes: [CGSize], width: CGFloat) -> [Line] {
        var lines: [Line] = []
        for (index, size) in sizes.enumerated() {
            // Half a point of slack: the width we asked for comes back rounded.
            if let last = lines.last, last.width + spacing + size.width <= width + 0.5 {
                lines[lines.count - 1].width += spacing + size.width
                lines[lines.count - 1].height = max(last.height, size.height)
            } else {
                lines.append(Line(width: size.width, height: size.height))
            }
            lines[lines.count - 1].items.append(index)
        }
        return lines
    }
}
