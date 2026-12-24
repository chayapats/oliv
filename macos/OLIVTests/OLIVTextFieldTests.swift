import SwiftUI
import XCTest
@testable import OLIV

/// The window's text field: Thai marks are drawn whole, and the keys do what
/// they do in any other field. Every window here stays off the screen.
@MainActor
final class OLIVTextFieldTests: XCTestCase {
    /// Marks above an upper vowel, and letters and vowels that go below the line.
    private static let marks = "เดี๋ยว พรุ่งนี้ ที่นี่ ปั๊ม กี่ปี่ ผู้ใหญ่ ญี่ปุ่น ฐานกฎ"

    private enum Focus: CaseIterable { case none, cursor, selected }

    private final class Box: ObservableObject {
        @Published var text = ""
        var submitted = 0, cancelled = 0
    }

    private struct Fields: View {
        @ObservedObject var box: Box
        @ObservedObject var second: Box
        var submits = false
        var singleLine = false
        var body: some View {
            VStack {
                OLIVTextField(label: "First", text: $box.text, prompt: "Say something", singleLine: singleLine,
                              onSubmit: submits ? { box.submitted += 1 } : nil, onCancel: { box.cancelled += 1 })
                OLIVTextField(label: "Second", text: $second.text)
            }
            .padding(20)
        }
    }

    /// A page that says where the cursor is, like "My words".
    private struct Page: View {
        enum Field { case first, second }
        final class Where: ObservableObject { @Published var field: Field? }

        @ObservedObject var place: Where
        @ObservedObject var box: Box
        var body: some View {
            VStack {
                OLIVTextField(label: "First", text: $box.text, focus: $place.field.isFocused(.first))
                OLIVTextField(label: "Second", text: .constant(""), focus: $place.field.isFocused(.second))
            }
            .padding(20)
        }
    }

    // MARK: Drawing

    /// SwiftUI's field lost 3 of 18 points here as soon as it had the cursor.
    func testNoMarkIsCutOff() throws {
        for dark in [false, true] {
            let free = height(Text(verbatim: Self.marks).font(.system(size: 13.5))
                .foregroundStyle(WindowStyle.ink).fixedSize().padding(40), dark: dark)
            XCTAssertGreaterThan(free, 17)
            for style in [OLIVTextField.Style.compact, .large] {
                for focus in Focus.allCases {
                    let heights = (1...3).map { lines in
                        height(OLIVTextField(label: "", text: .constant(Array(repeating: Self.marks, count: lines)
                            .joined(separator: "\n")), style: style).frame(width: 480).padding(40), dark: dark, focus: focus)
                    }
                    let what = "\(style), dark \(dark), \(focus)"
                    XCTAssertEqual(heights[0], free, accuracy: 0.51, what)
                    // Each further line adds the same: what is left is one whole line.
                    XCTAssertEqual(2 * heights[1] - heights[2], free, accuracy: 0.51, "several lines, " + what)
                }
            }
        }
    }

    /// The prompt of the field for a key is Thai too.
    func testNoMarkIsCutOffInThePromptForAKey() {
        for dark in [false, true] {
            let free = height(Text(verbatim: Self.marks).font(.system(size: 13.5))
                .foregroundStyle(WindowStyle.dim).fixedSize().padding(40), dark: dark, faint: true)
            let field = OLIVSecureField(label: "", text: .constant(""), prompt: Self.marks).frame(width: 480).padding(40)
            XCTAssertEqual(height(field, dark: dark, faint: true), free, accuracy: 0.51, "dark \(dark)")
        }
    }

    /// Height in points from the highest to the lowest pixel of the words.
    private func height(_ view: some View, dark: Bool, focus: Focus = .none, faint: Bool = false) -> Double {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view.background(WindowStyle.field)
            .environment(\.colorScheme, dark ? .dark : .light))
        let window = offscreen(host, size: host.fittingSize, appearance: appearance)
        if focus != .none, let field = textViews(in: host).first {
            window.makeFirstResponder(field)
            field.insertionPointColor = .clear
            if focus == .selected { field.selectAll(nil) }
        }
        settle(host)
        let scale = 4
        let size = host.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                                   pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        // The words only: not the border, nor anything outside it.
        let edge = 34 * scale
        var rows: [Int] = []
        for y in edge..<(rep.pixelsHigh - edge) {
            for x in (edge + 8 * scale)..<(rep.pixelsWide - edge - 8 * scale) {
                let light = rep.colorAt(x: x, y: y)!.redComponent
                let ink = faint ? (dark ? 0.45 : 0.6) : (dark ? 0.75 : 0.35)
                if dark ? light > ink : light < ink { rows.append(y); break }
            }
        }
        window.contentView = nil
        guard let top = rows.first, let bottom = rows.last else { XCTFail("nothing drawn"); return 0 }
        return Double(bottom - top) / Double(scale)
    }

    // MARK: Behaviour

    func testTypingReachesTheTextAndTheTextReachesTheField() throws {
        let (box, _, views, host) = try fields()
        views[0].insertText("เดี๋ยว", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(box.text, "เดี๋ยว")
        box.text = "พรุ่งนี้"
        settle(host)
        XCTAssertEqual(views[0].string, "พรุ่งนี้")
        XCTAssertEqual(views[0].selectedRange(), NSRange(location: ("พรุ่งนี้" as NSString).length, length: 0),
                       "the next key adds to the text, it doesn't replace it")
    }

    func testReturnEscapeAndTab() throws {
        let (box, _, views, host) = try fields(submits: true)
        host.window?.makeFirstResponder(views[0])
        views[0].insertText("one", replacementRange: NSRange(location: 0, length: 0))
        views[0].doCommand(by: #selector(NSResponder.insertNewline(_:)))
        views[0].doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(box.submitted, 1)
        XCTAssertEqual(box.cancelled, 1)
        XCTAssertEqual(box.text, "one")
        views[0].doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(box.text, "one", "Tab moves on, it doesn't type")
        XCTAssertTrue(host.window?.firstResponder === views[1], "\(String(describing: host.window?.firstResponder))")
        views[1].doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        XCTAssertTrue(host.window?.firstResponder === views[0], "\(String(describing: host.window?.firstResponder))")
    }

    func testThePageMovesTheCursorAndLearnsWhereItWent() throws {
        let place = Page.Where()
        let host = NSHostingView(rootView: Page(place: place, box: Box()))
        let window = offscreen(host, size: NSSize(width: 360, height: 200), appearance: NSAppearance(named: .aqua)!)
        settle(host)
        let views = textViews(in: host)
        XCTAssertNil(place.field)
        for (field, view) in [(Page.Field.second, views[1]), (.first, views[0])] {
            place.field = field
            settle(host)
            XCTAssertTrue(window.firstResponder === view, "\(field)")
            XCTAssertEqual(place.field, field)
        }
        views[0].doCommand(by: #selector(NSResponder.insertTab(_:)))
        settle(host)
        XCTAssertEqual(place.field, .second, "Tab")
        window.makeFirstResponder(nil)
        settle(host)
        XCTAssertNil(place.field)
        XCTAssertFalse(views.contains { $0 === window.firstResponder })
        // The same field once more.
        place.field = .second
        settle(host)
        XCTAssertTrue(window.firstResponder === views[1])
    }

    func testASingleLineFieldTakesNoLineBreaks() throws {
        let (box, _, views, _) = try fields(singleLine: true)
        views[0].doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(box.text, "")
        views[0].insertText("Grafana\nแดชบอร์ด\n", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(box.text, "Grafana แดชบอร์ด")
    }

    func testTheFieldGrowsWithTheText() throws {
        let (box, _, views, host) = try fields()
        let one = views[0].enclosingScrollView!.frame.height
        box.text = String(repeating: Self.marks + " ", count: 2)
        settle(host)
        let more = views[0].enclosingScrollView!.frame.height
        XCTAssertGreaterThan(more, one + 14)
        XCTAssertLessThanOrEqual(views[0].frame.height, more + 0.5, "nothing to scroll yet")
        box.text = String(repeating: "ก\n", count: 40)
        settle(host)
        XCTAssertLessThan(views[0].enclosingScrollView!.frame.height, one * 7, "then it scrolls")
    }

    func testVoiceOverReadsWhatTheFieldIsFor() throws {
        let (_, _, views, _) = try fields()
        XCTAssertEqual(views[0].accessibilityLabel(), "First")
        XCTAssertEqual(views[0].accessibilityPlaceholderValue(), "Say something")
    }

    /// A dictation is pasted with ⌘V, also into OLIV's own window, where no
    /// Edit menu may be there to answer it.
    func testTheFieldAnswersTheEditingKeysItself() throws {
        XCTAssertNil(NSApp.mainMenu, "this host has no menus")
        let (box, _, views, host) = try fields()
        let window = try XCTUnwrap(host.window)
        window.makeFirstResponder(views[0])
        views[0].insertText("เดี๋ยว", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(window.performKeyEquivalent(with: key("a", 0)))
        XCTAssertEqual(views[0].selectedRange().length, ("เดี๋ยว" as NSString).length)
        XCTAssertTrue(window.performKeyEquivalent(with: key("z", 6)))
        XCTAssertEqual(box.text, "")
        XCTAssertTrue(window.performKeyEquivalent(with: key("z", 6, [.command, .shift])))
        XCTAssertEqual(box.text, "เดี๋ยว")

        XCTAssertEqual(FieldTextView.command(for: key("v", 9)), #selector(NSText.paste(_:)))
        XCTAssertEqual(FieldTextView.command(for: key("อ", 9)), #selector(NSText.paste(_:)), "Thai layout")
        XCTAssertEqual(FieldTextView.command(for: key("k", 9)), nil, "Dvorak: that key is not V")
        XCTAssertEqual(FieldTextView.command(for: key("v", 47)), #selector(NSText.paste(_:)), "Dvorak")
        XCTAssertEqual(FieldTextView.command(for: key("c", 8)), #selector(NSText.copy(_:)))
        XCTAssertEqual(FieldTextView.command(for: key("x", 7)), #selector(NSText.cut(_:)))
        XCTAssertNil(FieldTextView.command(for: key("v", 9, [.command, .option])))
        XCTAssertNil(FieldTextView.command(for: key("v", 9, [])))
    }

    private func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)!
    }

    // MARK: Helpers

    private func fields(submits: Bool = false, singleLine: Bool = false) throws
        -> (Box, Box, [NSTextView], NSView) {
        let box = Box(), second = Box()
        let host = NSHostingView(rootView: Fields(box: box, second: second, submits: submits, singleLine: singleLine))
        _ = offscreen(host, size: NSSize(width: 360, height: 400), appearance: NSAppearance(named: .aqua)!)
        settle(host)
        let views = textViews(in: host)
        XCTAssertEqual(views.count, 2)
        return (box, second, views, host)
    }

    private func offscreen(_ view: NSView, size: NSSize, appearance: NSAppearance) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = view
        addTeardownBlock { @MainActor in window.contentView = nil }
        return window
    }

    private func settle(_ view: NSView) {
        for _ in 0..<3 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func textViews(in view: NSView) -> [NSTextView] {
        if let found = view as? NSTextView { return [found] }
        return view.subviews.flatMap { textViews(in: $0) }
            .sorted { $0.convert(NSPoint.zero, to: nil).y > $1.convert(NSPoint.zero, to: nil).y }
    }
}
