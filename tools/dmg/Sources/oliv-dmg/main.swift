import Foundation
import AppKit
import DSStore

enum ToolError: Error { case usage, missingImage, invalidStore, captionTooWide }

/// Finder decides how much of the picture shows: a title bar on top, for some
/// people a path bar and a status bar below, and a window manager may make the
/// window any size. So the words are at the top, nothing that matters is below
/// `alwaysVisible`, and the picture fades to white, which is what Finder paints
/// around it (in dark mode too).
enum Design {
    static let window = NSSize(width: 660, height: 480)
    static let alwaysVisible: CGFloat = 390
    static let picture = NSSize(width: 900, height: 640)
    static let app = NSPoint(x: 165, y: 205), applications = NSPoint(x: 495, y: 205)
    static let captions = [("Drag OLIV into the Applications folder", 18.0, NSFont.Weight.semibold, 24.0),
                           ("ลาก OLIV ไปใส่ในโฟลเดอร์ Applications", 15.0, .regular, 52.0)]
    /// Shown by Finders that show hidden files; out of the way there.
    static let hidden = [".background", ".VolumeIcon.icns", ".DS_Store", ".fseventsd", ".Trashes"]
}

func layout(_ volume: URL) throws {
    var store = DSStore()
    try store.setIconPosition(for: "OLIV.app", x: Int(Design.app.x), y: Int(Design.app.y))
    try store.setIconPosition(for: "Applications", x: Int(Design.applications.x), y: Int(Design.applications.y))
    for (n, name) in Design.hidden.enumerated() { try store.setIconPosition(for: name, x: 165 + 160 * n, y: 900) }
    let (width, height) = (Int(Design.window.width), Int(Design.window.height))
    try store.setWindowBounds(top: 140, left: 200, bottom: 140 + height, right: 200 + width)
    store.setWindowSettings(.init(windowBounds: "{{200, 140}, {\(width), \(height)}}",
        sidebarWidth: 0, containerShowSidebar: false, showSidebar: false,
        showTabView: false, showToolbar: false, showStatusBar: false, showPathBar: false))
    store.setViewStyle(.iconView)
    store.setIconViewSettings(.init(showIconPreview: true, showItemInfo: false,
        labelOnBottom: true, textSize: 13, iconSize: 128, arrangeBy: "none"))
    // Native alias records must be created on the mounted image itself.
    try store.setBackgroundPicture(imageURL: volume.appendingPathComponent(".background/bg.tiff"), relativeTo: volume)
    let url = volume.appendingPathComponent(".DS_Store")
    try store.write(to: url)
    try verify(volume)
}
func verify(_ volume: URL) throws {
    let store = try DSStore.read(from: volume.appendingPathComponent(".DS_Store"))
    guard let app = store.iconPosition(for: "OLIV.app"), app.x == Int(Design.app.x), app.y == Int(Design.app.y),
          let applications = store.iconPosition(for: "Applications"), applications.x == Int(Design.applications.x),
          store.iconViewSettings()?.iconSize == 128,
          case .picture = store.background() else { throw ToolError.invalidStore }
    print("Finder layout verified")
}

/// assets/dmg/scene.png (and @2x) with the words and the arrow on it, as one
/// picture for both kinds of screens: assets/dmg/bg.tiff.
func renderBackground(_ root: URL) throws {
    let assets = root.appendingPathComponent("assets/dmg"), size = Design.picture
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("oliv-dmg-\(ProcessInfo.processInfo.processIdentifier)")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    var pages: [String] = []
    for scale in [1, 2] {
        let scene = assets.appendingPathComponent(scale == 1 ? "scene.png" : "scene@2x.png")
        guard let picture = NSBitmapImageRep(data: try Data(contentsOf: scene)),
              picture.pixelsWide == Int(size.width) * scale, picture.pixelsHigh == Int(size.height) * scale,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: picture.pixelsWide,
                pixelsHigh: picture.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { throw ToolError.missingImage }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        picture.draw(in: NSRect(origin: .zero, size: size))
        /// Everything here counts from the top, as Finder does.
        func up(_ y: CGFloat) -> CGFloat { size.height - y }

        let green = NSColor(red: 111/255, green: 133/255, blue: 58/255, alpha: 1), y = up(Design.app.y)
        green.setStroke()
        let arrow = NSBezierPath(); arrow.lineWidth = 7; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
        arrow.move(to: NSPoint(x: 266, y: y - 4))
        arrow.curve(to: NSPoint(x: 394, y: y - 4), controlPoint1: NSPoint(x: 302, y: y + 18), controlPoint2: NSPoint(x: 358, y: y + 18))
        arrow.move(to: NSPoint(x: 377, y: y + 17)); arrow.line(to: NSPoint(x: 396, y: y - 5)); arrow.line(to: NSPoint(x: 368, y: y - 13))
        arrow.stroke()

        let ink = NSColor(red: 48/255, green: 52/255, blue: 34/255, alpha: 1)
        for (words, points, weight, top) in Design.captions {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: points, weight: weight), .foregroundColor: ink]
            let caption = words as NSString, box = caption.size(withAttributes: attributes)
            guard box.width < Design.window.width - 60 else { throw ToolError.captionTooWide }
            caption.draw(at: NSPoint(x: (Design.window.width - box.width)/2, y: up(top) - box.height), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let page = rep.tiffRepresentation(using: .lzw, factor: 0) else { throw ToolError.missingImage }
        // By this name tiffutil knows which page is for Retina.
        let file = work.appendingPathComponent(scale == 1 ? "bg.tiff" : "bg@2x.tiff")
        try page.write(to: file)
        pages.append(file.path)
    }
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
    process.arguments = ["-cathidpicheck"] + pages + ["-out", assets.appendingPathComponent("bg.tiff").path]
    try process.run(); process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw ToolError.missingImage }
}

guard CommandLine.arguments.count == 3 else { throw ToolError.usage }
let url = URL(fileURLWithPath: CommandLine.arguments[2])
switch CommandLine.arguments[1] {
case "layout": try layout(url)
case "verify": try verify(url)
case "background": try renderBackground(url)
default: throw ToolError.usage
}
