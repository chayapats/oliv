// The download, which takes minutes, as something to look at: the olive walks
// along the bar, says something new now and then, and there is a little party
// when OLIV X1 is here.
//
// Nothing runs by itself. The olive walks on when another percent has arrived, the
// line changes every few seconds, the party is over in three. While the window
// can't be seen nothing moves at all, and with Reduce Motion never.

import SwiftUI

// MARK: - How long

/// How fast the download has been lately, and how long the rest will take.
struct DownloadPace {
    static let window: TimeInterval = 20
    /// Too short to say anything.
    static let patience: TimeInterval = 3

    private var samples: [(time: TimeInterval, bytes: Int64)] = []

    mutating func add(_ bytes: Int64, at time: TimeInterval) {
        if let last = samples.last {
            // Less than before: a file came broken and starts again.
            if bytes < last.bytes { samples = [] } else if time - last.time < 0.5 { return }
        }
        samples.append((time, bytes))
        while samples.count > 2, time - samples[1].time >= Self.window { samples.removeFirst() }
    }

    /// Rounded up, and from twenty on to every five: a number that jumps about
    /// is of no use.
    func minutesLeft(of total: Int64) -> Int? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= Self.patience,
              last.bytes > first.bytes, total >= last.bytes else { return nil }
        let seconds = Double(total - last.bytes) * (last.time - first.time) / Double(last.bytes - first.bytes)
        let minutes = Int(min(seconds / 60, 60 * 99).rounded(.up))
        return minutes < 20 ? max(1, minutes) : (minutes + 4) / 5 * 5
    }

    static func text(_ minutes: Int) -> String {
        switch minutes {
        case ...1: return String(localized: "Less than a minute left")
        case ..<60: return String(localized: "About \(minutes) min left")
        case ..<120: return String(localized: "More than an hour left")
        default: return String(localized: "More than \(minutes / 60) hours left")
        }
    }
}

// MARK: - What the olive says

enum DownloadLine {
    /// Every one is true for a model on this Mac, and none is about how good it is.
    static var all: [String] {
        [String(localized: "It’s a big one, but only once. Go and get a drink!"),
         String(localized: "Your voice stays on this Mac. It isn’t sent anywhere."),
         String(localized: "Once it’s here, no internet is needed. Not even on a plane."),
         String(localized: "Something to say first: “I’ll forward the email after lunch.”"),
         String(localized: "You can close this window. The download goes on."),
         String(localized: "Thai, English or both in one sentence: just say it."),
         String(localized: "Is there a name everybody spells wrong? Add it in My words."),
         String(localized: "If the internet drops, it picks up where it left off.")]
    }

    static let seconds: TimeInterval = 8
}

// MARK: - The scene

struct DownloadScene: View {
    enum Phase { case running, paused, checking }

    let phase: Phase
    let received: Int64
    let total: Int64
    let minutesLeft: Int?

    /// nil for a state without a bar.
    init?(_ state: ModelStoreState, total: Int64, minutesLeft: Int? = nil) {
        self.minutesLeft = minutesLeft
        switch state {
        case .downloading(let received, let total): (phase, self.received, self.total) = (.running, received, total)
        case .paused(let received, let total): (phase, self.received, self.total) = (.paused, received, total)
        case .verifying: (phase, received, self.total) = (.checking, total, total)
        case .missing, .ready, .failed: return nil
        }
    }

    @State private var width: CGFloat = 0
    @State private var line = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowShows) private var windowShows
    @Environment(\.stillPictures) private var still
    @Environment(\.tightPage) private var tight

    private var olive: CGFloat { tight ? 92 : 116 }

    private var fraction: Double { total > 0 ? min(1, max(0, Double(received) / Double(total))) : 0 }
    private var percent: Int { Int(fraction * 100) }
    /// Left edge of the olive, which stands where the bar ends. In half points,
    /// like the bar: less is not worth drawing again.
    private var place: CGFloat {
        let wide = olive * 0.95
        return (min(max(0, width * fraction - wide / 2), max(0, width - wide)) * 2).rounded() / 2
    }

    private var mood: Mascot.Mood {
        switch phase {
        case .running: return .carry
        case .paused: return .sleep
        case .checking: return .ok
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if phase == .running {
                    // With Reduce Motion the line changes with the download, not by a clock.
                    OliveSays(line: reduceMotion ? percent * DownloadLine.all.count / 101 : line, tip: place + olive * 0.475)
                }
                Mascot(mood: mood, height: olive, news: percent)
                    .offset(x: place)
                    .padding(.bottom, -6)   // its feet are on the bar
                    .zIndex(1)
                DownloadBar(fraction: (fraction * 800).rounded(.down) / 800)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            DownloadNumbers(percent: percent, size: ByteText.progress(received, of: total),
                            time: phase == .running ? minutesLeft.map(DownloadPace.text) ?? " " : nil)
        }
        .task(id: phase == .running && windowShows && !reduceMotion && !still) {
            guard phase == .running, windowShows, !reduceMotion, !still else { return }
            while true {
                do { try await Task.sleep(for: .seconds(DownloadLine.seconds)) } catch { return }
                withAnimation(.easeInOut(duration: 0.35)) { line += 1 }
            }
        }
    }
}

// Views of their own: most reports change nothing here.

private struct OliveSays: View {
    let line: Int
    let tip: CGFloat

    var body: some View {
        let lines = DownloadLine.all
        let shown = line % lines.count
        ZStack(alignment: .leading) {
            // As high as the longest line needs, so nothing below it jumps.
            ForEach(lines, id: \.self) { Text(verbatim: $0).hidden() }
            Text(verbatim: lines[shown]).id(shown).transition(.opacity)
        }
        .textSize(14)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .padding(.bottom, SpeechBubble.tail)
        .background {
            SpeechBubble(tip: tip).fill(WindowStyle.paper)
            SpeechBubble(tip: tip).stroke(WindowStyle.line)
        }
    }
}

private struct DownloadNumbers: View {
    let percent: Int
    let size: String
    /// Blank while nobody can tell yet: its room is kept.
    let time: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(percent)%").textSize(25, .bold).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: size).textSize(13, .medium)
                if let time { Text(verbatim: time).textSize(12.5).foregroundStyle(WindowStyle.dim) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
    }
}

/// A round box with a small tail that points down at `tip`.
struct SpeechBubble: Shape {
    static let tail: CGFloat = 8
    var tip: CGFloat

    func path(in rect: CGRect) -> Path {
        let corner = SettingsStyle.boxCorner
        let box = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - Self.tail)
        let tip = min(max(tip, corner + Self.tail), max(corner + Self.tail, rect.width - corner - Self.tail))
        var path = Path(roundedRect: box, cornerRadius: corner, style: .continuous)
        var tail = Path()
        tail.move(to: CGPoint(x: tip - Self.tail, y: box.maxY - 1))
        tail.addQuadCurve(to: CGPoint(x: tip, y: rect.maxY), control: CGPoint(x: tip - 2, y: box.maxY + 1))
        tail.addQuadCurve(to: CGPoint(x: tip + Self.tail, y: box.maxY - 1), control: CGPoint(x: tip + 2, y: box.maxY + 1))
        tail.closeSubpath()
        path = path.union(tail)
        return path
    }
}

// MARK: - The party

/// Leaves and paper in the colours of the olive, once per `parties`.
struct Party: View {
    let parties: Int
    static let seconds: TimeInterval = 3

    @State private var began: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowShows) private var windowShows
    @Environment(\.stillPictures) private var still

    var body: some View {
        Group {
            if let began {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !windowShows)) { timeline in
                    Confetti(time: timeline.date.timeIntervalSince(began))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: parties) {
            guard parties > 0, windowShows, !reduceMotion, !still else { return }
            began = .now
            try? await Task.sleep(for: .seconds(Self.seconds))
            began = nil
        }
    }
}

/// The party `time` seconds after it began.
struct Confetti: View {
    let time: TimeInterval

    private static let colors = [color(0x8FB04A), color(0x526E29), color(0xD94F3D), color(0xF2C14E), color(0xF4EBD0)]

    private static func color(_ hex: Int) -> Color {
        let red = Double(hex >> 16 & 0xFF), green = Double(hex >> 8 & 0xFF), blue = Double(hex & 0xFF)
        return Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255)
    }

    /// The same every time: a number between 0 and 1 for piece `i`.
    private static func chance(_ i: Int, _ salt: Double) -> Double {
        let x = sin(Double(i) * 12.9898 + salt * 78.233) * 43758.5453
        return x - x.rounded(.down)
    }

    var body: some View {
        Canvas { canvas, size in
            for i in 0..<70 {
                let start = Self.chance(i, 1) * 0.6
                let age = time - start
                guard age > 0 else { continue }
                let speed = 0.42 + Self.chance(i, 2) * 0.3
                let x = Self.chance(i, 3) * size.width + sin(age * 3 + Double(i)) * 14
                let y = -20 + age * speed * size.height
                guard y < size.height + 20 else { continue }
                var piece = canvas
                piece.opacity = min(1, max(0, (Party.seconds - time) / 0.6))
                piece.translateBy(x: x, y: y)
                piece.rotate(by: .radians(age * (2 + Self.chance(i, 4) * 4) + Double(i)))
                // Turning over, seen from the side for a moment.
                piece.scaleBy(x: 1, y: 0.35 + 0.65 * abs(cos(age * 4 + Double(i))))
                let rect = CGRect(x: -4, y: -6, width: 8, height: 12)
                let shape = i % 3 == 0 ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 1.5)
                piece.fill(shape, with: .color(Self.colors[i % Self.colors.count]))
            }
        }
    }
}
