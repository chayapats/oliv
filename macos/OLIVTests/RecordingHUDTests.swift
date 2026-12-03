// The recording pill between dictations (it must cost nothing) and on the
// desktop in front (it must be there). The pill is briefly shown on screen.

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

    // MARK: Helpers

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
