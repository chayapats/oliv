// The olive of OLIV: it shows how things are before anybody has read a word.
//
// It moves only when something has just happened: it waves once when the window
// opens, hops once at good news, and walks a few steps when more of a download
// has arrived. All of it is over in two seconds and leaves a still picture, so
// an open window costs nothing. With Reduce Motion, and while
// nobody can see the window, it is always a still picture.

import SwiftUI

struct Mascot: View {
    enum Mood: String, CaseIterable {
        case wave = "MascotWave", laugh = "MascotLaugh", ok = "MascotOK", love = "MascotLove", wai = "MascotWai"
        case sleep = "MascotSleep", shock = "MascotShock", party = "MascotParty"
        /// Walks to the right with a parcel.
        case carry = "MascotDownload00"

        var isHappy: Bool { self != .sleep && self != .shock }
    }

    /// Beside a page's title, and in an empty list.
    static let small: CGFloat = 52

    let mood: Mood
    var height: CGFloat = 100
    /// Waves when it appears, if there is nothing wrong.
    var greets = false
    /// Hops when it appears.
    var cheers = false
    /// Hops when this changes, though the mood is the same, or walks on.
    var news = 0

    /// 0 is the picture of the mood itself.
    @State private var frame = 0
    @State private var hops = 0
    @State private var walks = false
    /// Pictures still to come of the walk.
    @State private var stepsLeft = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stillPictures) private var still
    @Environment(\.windowShows) private var windowShows

    private var moves: Bool { windowShows && !still && !reduceMotion }

    var body: some View {
        Image(picture)
            .resizable().interpolation(.high)
            .frame(width: height * 0.95, height: height)
            .keyframeAnimator(initialValue: Hop(), trigger: hops) { olive, hop in
                olive.scaleEffect(x: 2 - hop.stretch, y: hop.stretch, anchor: .bottom).offset(y: -hop.lift * height)
            } keyframes: { _ in
                KeyframeTrack(\.stretch) {
                    CubicKeyframe(0.9, duration: 0.1)
                    CubicKeyframe(1.06, duration: 0.14)
                    CubicKeyframe(0.93, duration: 0.18)
                    CubicKeyframe(1, duration: 0.18)
                }
                KeyframeTrack(\.lift) {
                    LinearKeyframe(0, duration: 0.1)
                    CubicKeyframe(0.12, duration: 0.16)
                    CubicKeyframe(0, duration: 0.14)
                }
            }
            .onChange(of: mood) { _, mood in
                (frame, stepsLeft) = (0, 0)
                if mood.isHappy { hop() }
            }
            .onChange(of: news) { if mood == .carry { walk() } else { hop() } }
            .task(id: walks) { if walks { await goOn() } }
            .task {
                if cheers { hop() }
                if greets, mood == .wave { await wave() }
            }
            .accessibilityHidden(true)
    }

    private struct Hop {
        var stretch: CGFloat = 1
        var lift: CGFloat = 0
    }

    private var picture: String {
        switch mood {
        case .wave where frame > 0: return String(format: "MascotWave%02d", frame)
        case .carry: return String(format: "MascotDownload%02d", frame)
        default: return mood.rawValue
        }
    }

    private func hop() { if moves { hops += 1 } }

    /// Two seconds from now, however often it is told in between.
    private func walk() {
        guard moves else { return }
        stepsLeft = 24
        walks = true
    }

    private func goOn() async {
        // It stops where it began, with both feet down.
        while mood == .carry, stepsLeft > 0 || frame > 0 {
            frame = (frame + 1) % 12
            stepsLeft -= 1
            do { try await Task.sleep(for: .milliseconds(83)) } catch { return }
        }
        walks = false
    }

    /// Twice through the pictures of the arm, then still.
    private func wave() async {
        guard moves else { return }
        for step in 1..<24 {
            frame = step % 12
            do { try await Task.sleep(for: .milliseconds(80)) } catch { break }
        }
        frame = 0
    }
}

private struct StillPicturesKey: EnvironmentKey { static let defaultValue = false }
private struct WindowShowsKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// On in pictures of the window: they show everything as it stays.
    var stillPictures: Bool {
        get { self[StillPicturesKey.self] }
        set { self[StillPicturesKey.self] = newValue }
    }

    /// Some of the window can be seen: it is not behind other windows, on
    /// another desktop or in the Dock. Set by the window.
    var windowShows: Bool {
        get { self[WindowShowsKey.self] }
        set { self[WindowShowsKey.self] = newValue }
    }
}

/// An empty list: what will be here, and how to get it.
struct EmptyNote<Action: View>: View {
    let mood: Mascot.Mood
    let title: Text
    var detail: Text?
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 12) {
            Mascot(mood: mood, height: Mascot.small)
            VStack(alignment: .leading, spacing: 3) {
                title.textSize(13.5, .semibold)
                detail?.textSize(12.5).foregroundStyle(WindowStyle.dim)
                action()
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }
}

extension EmptyNote where Action == EmptyView {
    init(mood: Mascot.Mood, title: Text, detail: Text? = nil) {
        self.init(mood: mood, title: title, detail: detail) { EmptyView() }
    }
}
