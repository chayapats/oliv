// The recording pill between dictations (it must cost nothing), on the desktop
// in front (it must be there) and its waveform (layers on screen). The pill is
// briefly shown on screen.

import AppKit
import SwiftUI
import XCTest
@testable import OLIV

@MainActor
final class RecordingHUDTests: XCTestCase {
    /// A hidden window does not stop SwiftUI. Left in the hidden pill, the
    /// breathing dots' timeline kept OLIV at about 10% CPU from one dictation
    /// to the next. Off screen, the view holds nothing.
    func testViewIsEmptyWhileThePillIsOffScreen() {
        let model = HUDModel()
        for phase in [HUDPhase.warming, .recording, .processing] {
            model.phase = phase
            model.isShown = true
            XCTAssertGreaterThan(drawnPixels(model), 0, "\(phase)")
            model.isShown = false
            XCTAssertEqual(drawnPixels(model), 0, "\(phase)")
        }
    }

    func testPillIsEmptiedOnceHiddenAndFilledWhenShown() async throws {
        let hud = RecordingHUDController()
        hud.show(phase: .processing)
        XCTAssertTrue(hud.model.isShown)
        hud.hide()
        XCTAssertTrue(hud.model.isShown, "still drawn while it fades out")
        try await wait("ordered out") { hud.panel?.isVisible == false }
        XCTAssertFalse(hud.model.isShown)

        hud.show(phase: .warming)
        XCTAssertTrue(hud.model.isShown)
        // A press during the fade keeps the pill: the fade's end must not empty it.
        hud.hide()
        hud.show(phase: .recording)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(hud.model.isShown)
        XCTAssertEqual(hud.panel?.isVisible, true)

        hud.hide()
        try await wait("ordered out") { hud.panel?.isVisible == false }
        XCTAssertFalse(hud.model.isShown)
    }

    /// When any app leaves full screen, macOS leaves a window that was on all
    /// Spaces on one desktop only, still reporting canJoinAllSpaces. Ordering
    /// it front then showed the pill on that desktop alone. Needs a second
    /// desktop, and the window-server calls that put the window in that state.
    func testPillLeftOnAnotherDesktopComesToTheOneInFront() async throws {
        guard let server = WindowServer() else { throw XCTSkip("window-server calls not found") }
        let hud = RecordingHUDController()
        hud.show(phase: .recording)
        let panel = try XCTUnwrap(hud.panel)
        hud.hide()
        try await wait("ordered out") { !panel.isVisible }

        let everywhere = server.spaces(of: panel)
        let active = server.activeSpace
        guard let other = everywhere.first(where: { $0 != active }) else { throw XCTSkip("needs a second desktop") }
        server.remove(panel, from: everywhere.filter { $0 != other })
        try await wait("on one other desktop") { server.spaces(of: panel) == [other] }
        XCTAssertFalse(panel.isOnActiveSpace)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces), "AppKit does not notice")

        hud.show(phase: .warming)
        try await wait("on the desktop in front") {
            panel.isOnActiveSpace && panel.occlusionState.contains(.visible)
        }
        // The next show() asks for all Spaces again.
        hud.show(phase: .recording)
        try await wait("back on every desktop") { Set(server.spaces(of: panel)) == Set(everywhere) }

        hud.hide()
        try await wait("ordered out") { !panel.isVisible }
    }

    /// On screen the waveform's bars are layers, eased by Core Animation outside
    /// this process; SwiftUI eased them at about 20% of a core while the key was
    /// held. They follow the levels, and go with the rest of the pill.
    func testOnScreenWaveformIsDrawnInLayers() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      "Reduce Motion shows a level meter instead of the waveform")
        let hud = RecordingHUDController()
        hud.show(phase: .recording)
        try await wait("layer waveform", timeout: 15) { self.laidOutWaveform(of: hud)?.bars.count == HUDModel.barCount }
        let wave = try XCTUnwrap(laidOutWaveform(of: hud), "views in the pill: \(viewNames(in: hud.panel?.contentView))")
        let quiet = try XCTUnwrap(wave.bars.last).bounds.height
        for _ in 0..<12 { hud.update(level: 1) }
        try await wait("the newest bar grows", timeout: 15) {
            _ = self.laidOutWaveform(of: hud)
            return (wave.bars.last?.bounds.height ?? 0) > quiet + 10
        }
        XCTAssertEqual(wave.bars.first?.bounds.height, quiet, "older bars have not moved yet")

        hud.hide()
        try await wait("ordered out") { hud.panel?.isVisible == false }
        try await wait("emptied", timeout: 15) { self.laidOutWaveform(of: hud) == nil }
    }

    /// The same drawing in a window that is never shown.
    func testWaveformLayersFollowTheLevels() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      "Reduce Motion shows a level meter instead of the waveform")
        let model = HUDModel()
        model.phase = .recording
        model.isShown = true
        let host = NSHostingView(rootView: RecordingHUDView(model: model).environment(\.liveWaveform, true))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: HUDLayout.canvas), styleMask: .borderless,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let wave = try XCTUnwrap(waveform(in: host), "views in the pill: \(viewNames(in: host))")
        XCTAssertEqual(wave.bars.count, HUDModel.barCount)
        let quiet = try XCTUnwrap(wave.bars.last).bounds.height
        for _ in 0..<12 { model.push(level: 1) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(try XCTUnwrap(wave.bars.last).bounds.height, quiet + 10)
        XCTAssertEqual(wave.bars.first?.bounds.height, quiet, "older bars have not moved yet")
        XCTAssertFalse(window.isVisible)
    }

    /// The layers have to round to pixels themselves, as SwiftUI's layout did
    /// for its bars: crisp edges, centred, never touching.
    func testWaveformBarsSitOnPixels() {
        let size = CGSize(width: 88, height: 18)   // the pill's waveform
        let levels = (0..<HUDModel.barCount).map { Float($0) / Float(HUDModel.barCount - 1) }
        for scale in [1, 2] as [CGFloat] {
            let frames = WaveformGeometry.frames(levels: levels, in: size, scale: scale)
            XCTAssertEqual(frames.count, levels.count)
            for (i, frame) in frames.enumerated() {
                for edge in [frame.minX, frame.maxX, frame.minY, frame.maxY] {
                    XCTAssertEqual(edge * scale, (edge * scale).rounded(), accuracy: 1e-6, "bar \(i) at \(scale)x")
                }
                XCTAssertEqual(frame.midY, size.height / 2, accuracy: 1e-6, "bar \(i) at \(scale)x")
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, size.width)
                if i > 0 { XCTAssertGreaterThan(frame.minX, frames[i - 1].maxX, "bar \(i) at \(scale)x") }
            }
            XCTAssertEqual(frames[0].height, WaveformGeometry.minHeight, accuracy: 1 / scale, "silence")
            XCTAssertEqual(frames[levels.count - 1].height, size.height, accuracy: 1 / scale, "full level")
        }
        // What SwiftUI draws on a 2x display: 6-pixel bars, 7 where the rounding falls.
        let widths = WaveformGeometry.frames(levels: levels, in: size, scale: 2).map { Int(($0.width * 2).rounded()) }
        XCTAssertEqual(Set(widths), [6, 7])
    }

    // MARK: Helpers

    /// The pill's waveform view after a layout pass. SwiftUI builds and updates
    /// its AppKit views when the hosting view lays out; asking for that here
    /// keeps the test off the display's clock, which a hosted runner may tick
    /// slowly or not at all.
    private func laidOutWaveform(of hud: RecordingHUDController) -> WaveformLayerView? {
        guard let content = hud.panel?.contentView else { return nil }
        content.needsLayout = true
        content.layoutSubtreeIfNeeded()
        return waveform(in: content)
    }

    private func waveform(in view: NSView?) -> WaveformLayerView? {
        guard let view else { return nil }
        if let found = view as? WaveformLayerView { return found }
        return view.subviews.lazy.compactMap { self.waveform(in: $0) }.first
    }

    private func viewNames(in view: NSView?) -> [String] {
        guard let view else { return [] }
        return [String(describing: type(of: view))] + view.subviews.flatMap { self.viewNames(in: $0) }
    }

    /// How many pixels the pill view draws on its clear canvas.
    private func drawnPixels(_ model: HUDModel) -> Int {
        guard let image = ImageRenderer(content: RecordingHUDView(model: model)).cgImage else { return 0 }
        let bitmap = NSBitmapImageRep(cgImage: image)
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 {
                count += 1
            }
        }
        return count
    }

    private func wait(_ what: String, timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line,
                      until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < deadline else {
                XCTFail("timed out waiting: \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

/// The window server's own account of which Spaces a window is on, and the
/// call that takes it off some. Looked up at run time: no public API reaches
/// the state macOS leaves the pill in.
@MainActor
private struct WindowServer {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias ActiveSpace = @convention(c) (Int32) -> UInt64
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias RemoveFromSpaces = @convention(c) (Int32, CFArray, CFArray) -> Void

    private let connection: Int32
    private let getActiveSpace: ActiveSpace
    private let copySpaces: CopySpaces
    private let removeFromSpaces: RemoveFromSpaces

    init?() {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let main = dlsym(everyImage, "CGSMainConnectionID"),
              let active = dlsym(everyImage, "CGSGetActiveSpace"),
              let copy = dlsym(everyImage, "CGSCopySpacesForWindows"),
              let remove = dlsym(everyImage, "CGSRemoveWindowsFromSpaces") else { return nil }
        connection = unsafeBitCast(main, to: MainConnection.self)()
        getActiveSpace = unsafeBitCast(active, to: ActiveSpace.self)
        copySpaces = unsafeBitCast(copy, to: CopySpaces.self)
        removeFromSpaces = unsafeBitCast(remove, to: RemoveFromSpaces.self)
    }

    var activeSpace: UInt64 { getActiveSpace(connection) }

    func spaces(of window: NSWindow) -> [UInt64] {
        let all: Int32 = 7
        let list = copySpaces(connection, all, [NSNumber(value: window.windowNumber)] as CFArray)?.takeRetainedValue()
        return (list as? [NSNumber])?.map(\.uint64Value).sorted() ?? []
    }

    func remove(_ window: NSWindow, from spaces: [UInt64]) {
        removeFromSpaces(connection, [NSNumber(value: window.windowNumber)] as CFArray,
                         spaces.map { NSNumber(value: $0) } as CFArray)
    }
}
