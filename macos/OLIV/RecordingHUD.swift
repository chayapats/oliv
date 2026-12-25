// Floating recording HUD (W4-T2 Feature A) — a small, non-activating pill near
// the bottom of the focused screen, in the spirit of modern dictation-app recording
// indicator. It is the one on-screen surface for a menu-bar app whose whole
// point is that the user is mid-typing in ANOTHER app: it must show state
// without ever stealing focus.
//
//   • NSPanel(.nonactivatingPanel, level .popUpMenu, ignoresMouseEvents) shown
//     with orderFrontRegardless — never makeKey — so the frontmost app keeps
//     first responder. .canJoinAllSpaces + .fullScreenAuxiliary +
//     .canJoinAllApplications so it rides over other apps' native fullscreen
//     Spaces (iTerm2/herdr, WezTerm, etc.) — .statusBar alone is not enough on
//     modern macOS. Positioned on NSScreen.main (the screen with the focused
//     window) so multi-display users see it where they're looking.
//     hasShadow=false; the SwiftUI pill draws its own material chrome.
//
//   • RECORDING → a live waveform: 15 bars scrolling right-to-left, heights
//     driven by the REAL RMS levels AudioCapture streams (throttled to ~24 Hz),
//     smoothed so it glides instead of jitters. On screen the bars are Core
//     Animation layers: the glide is computed outside this process (see
//     WaveformLayerView). Under Reduce Motion it degrades to a calm horizontal
//     level meter (no scrolling).
//
//   • PROCESSING (key released, STT+cleanup in flight) → the same pill switches
//     to a calm indeterminate state: gentle breathing dots + "Writing it down…"
//     (a static waveform glyph under Reduce Motion).
//
//   • NOTICE → something needs the user: what happened, and under it what to do
//     next ("It’s copied. Press ⌘V"). Read aloud when VoiceOver is on.
//
//   The pill never names an engine: only what it is doing.
//
//   • Show/hide are quick alpha fades; hide() orders the panel out when done
//     and empties the view: a hidden window does not stop SwiftUI, and the
//     dots left in it kept the app at about 10% CPU between dictations.
//
// Pure AppKit/SwiftUI, no third-party deps. Driven entirely by
// DictationController's status transitions — the pill mirrors the state machine.

import AppKit
import SwiftUI

/// The pill's visual states. `recording`/`processing` are the subset of
/// DictationStatus (idle simply hides the HUD). `notice` is the A1/A2 reliability
/// state: a brief, auto-hiding message (icon + text from the model) shown when an
/// utterance failed or the paste couldn't be synthesized — so a drop is never
/// silent.
/// `warming` is the microphone setup state: the hotkey is down but the input device
/// has not delivered a single non-zero frame yet (an AirPods HFP link takes
/// 0.5–3 s to come up, emitting digital zeros meanwhile). Recording has NOT
/// started — showing the recording pill here is what made a whole utterance
/// vanish into a dead mic without the user ever being told.
enum HUDPhase: Equatable { case warming, recording, processing, notice }

/// What the pill says when something needs the user: what happened, and what to
/// do next. A plain confirmation has no title.
struct HUDNotice: Equatable {
    var title: String?
    let text: String
    let symbol: String

    /// Long enough to read twice: a notice with a title asks for something.
    var duration: TimeInterval { title == nil ? 2.4 : 4.5 }

    /// The paste could not be typed (no Accessibility, or a password field).
    static var textCopied: HUDNotice {
        HUDNotice(title: String(localized: "Couldn’t paste here"),
                  text: String(localized: "It’s copied. Press ⌘V"), symbol: "doc.on.clipboard")
    }

    /// The key came up before the microphone gave any sound.
    static var micNotReady: HUDNotice {
        HUDNotice(title: String(localized: "The microphone wasn’t ready"),
                  text: String(localized: "Hold the key and say it again"), symbol: "mic.slash.fill")
    }

    /// The key was held long enough for words and there was no voice.
    static var nothingHeard: HUDNotice {
        HUDNotice(title: String(localized: "No voice was heard"),
                  text: String(localized: "Move closer to the microphone and say it again"), symbol: "waveform.slash")
    }

    static var micFailed: HUDNotice {
        HUDNotice(title: String(localized: "Couldn’t open the microphone"),
                  text: String(localized: "Try again, or choose another one in Settings"), symbol: "mic.slash.fill")
    }

    /// `reason` comes from the server client, already in the user's language.
    static func notTranscribed(_ reason: String?) -> HUDNotice {
        HUDNotice(title: String(localized: "Nothing was typed"),
                  text: reason ?? String(localized: "Hold the key and say it again"),
                  symbol: "exclamationmark.triangle.fill")
    }

    /// The recording reached its longest length; the text up to there is typed.
    static func cutOff(minutes: Int) -> HUDNotice {
        HUDNotice(title: String(localized: "The end was cut off"),
                  text: String(localized: "You can speak for \(minutes) minutes at a time"),
                  symbol: "exclamationmark.triangle.fill")
    }
}

/// Owns the NSPanel + the SwiftUI host and exposes the three verbs the
/// coordinator drives: show(phase:), update(level:), hide(). @MainActor — all UI.
@MainActor
final class RecordingHUDController {
    let model = HUDModel()
    private(set) var panel: NSPanel?
    private var isVisible = false
    /// Bumped on each notice() so a stale auto-hide (from an earlier notice)
    /// never dismisses a newer one. See notice().
    private var noticeToken = 0
    /// Re-front the pill when the user switches Spaces while recording so it
    /// follows into a newly activated native-fullscreen terminal Space.
    private var spaceObserver: NSObjectProtocol?

    /// The pill draws inside a fixed, transparent, click-through canvas, so it
    /// can grow for live-preview text (#26) without resizing the window; it
    /// stays anchored where the compact pill always sat.
    private static let size = NSSize(width: HUDLayout.canvas.width, height: HUDLayout.canvas.height)
    private static let bottomMargin: CGFloat = 96 - HUDLayout.canvasInset   // pill sits 96 pt above the Dock
    /// Above menu-bar extras / status items; high enough to composite over
    /// native-fullscreen terminal hosts (iTerm2 + herdr). Still below screen-saver.
    private static let panelLevel: NSWindow.Level = .popUpMenu

    /// What the next pill says it is listening for.
    func setMode(_ mode: DictationMode) { model.mode = mode }

    /// Show (or re-purpose) the pill in `phase`. Idempotent: an already-visible
    /// pill just switches phase (no re-fade); recording resets the waveform.
    func show(phase: HUDPhase) {
        let panel = ensurePanel()
        model.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if phase == .recording && (!isVisible || model.phase != .recording) {
            model.resetHistory()
        }
        if phase != .recording || !isVisible { model.preview = LivePreviewLine(settled: "", tentative: "") }
        model.phase = phase
        model.isShown = true
        applyOverlayChrome(panel)
        position(panel)
        if isVisible {
            // Recover from a hide→show race: a stale hide completion can
            // orderOut the panel while isVisible stays true, after which every
            // later show() would early-return and never bring the pill back.
            // Also re-front when already "visible" but on the wrong Space
            // (native fullscreen terminal hosts drop auxiliary panels).
            if !panel.isVisible || !panel.isOnActiveSpace {
                panel.alphaValue = 1
                orderFront(panel)
            }
            return
        }
        isVisible = true
        panel.alphaValue = 0
        orderFront(panel)   // never makeKey — must NOT steal focus
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    /// Feed one live 0…1 input level to the waveform (no-op unless recording).
    func update(level: Float) {
        guard isVisible, model.phase == .recording else { return }
        model.push(level: level)
    }

    /// Live preview (#26): the newest words, tail first; settled words solid,
    /// tentative ones dimmer (#46). Recording only; the pill grows once and
    /// keeps its size until the key comes up.
    func update(preview line: LivePreviewLine) {
        guard isVisible, model.phase == .recording else { return }
        let tail = LivePreview.tail(line)
        guard !tail.isEmpty, tail != model.preview else { return }
        model.preview = tail
    }

    /// Acknowledge a hotkey press that arrived while still processing: pulse
    /// the visible pill so the ignored press reads as "busy", not "broken".
    /// No-op when the pill isn't on screen (HUD disabled / already idle).
    func flashBusy() {
        guard isVisible, !model.emphasized else { return }
        model.emphasized = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.model.emphasized = false
        }
    }

    /// A plain one-line notice (a confirmation).
    func notice(_ text: String, systemImage: String, duration: TimeInterval? = nil) {
        notice(HUDNotice(text: text, symbol: systemImage), duration: duration)
    }

    /// A1/A2: show a brief, self-dismissing notice — the
    /// end-of-utterance feedback for a failure/fallback. Shown REGARDLESS of the
    /// "show recording indicator" preference (that gates the cosmetic waveform;
    /// an error the user can't see defeats the whole reliability pass). If the
    /// processing pill is still up it morphs in place; otherwise it fades in.
    /// Auto-hides after `duration`, unless a newer notice or a new recording has
    /// taken over in the meantime (generation + phase guard).
    func notice(_ notice: HUDNotice, duration: TimeInterval? = nil) {
        noticeToken += 1
        let token = noticeToken
        model.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.notice = notice
        show(phase: .notice)
        announce(notice)
        DispatchQueue.main.asyncAfter(deadline: .now() + (duration ?? notice.duration)) { [weak self] in
            guard let self = self,
                  self.noticeToken == token,       // no newer notice replaced it
                  self.model.phase == .notice      // not superseded by a recording
            else { return }
            self.hide()
        }
    }

    /// The pill never takes the focus, so VoiceOver would pass over it.
    private func announce(_ notice: HUDNotice) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: [notice.title, notice.text].compactMap { $0 }.joined(separator: ". "),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Fade the pill out and order it off screen. Idempotent.
    /// Completion must not orderOut if show() raced in during the fade —
    /// otherwise the panel leaves the screen while isVisible stays true and
    /// every later press updates phase without ever calling orderFront again.
    func hide() {
        guard isVisible, let panel = panel else { return }
        isVisible = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self = self, !self.isVisible else { return }
            self.panel?.orderOut(nil)
            self.model.isShown = false
        })
    }

    // MARK: Panel

    private func ensurePanel() -> NSPanel {
        if let panel = panel { return panel }
        let rect = NSRect(origin: .zero, size: Self.size)
        let panel = NSPanel(contentRect: rect,
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        applyOverlayChrome(panel)
        panel.contentView = NSHostingView(
            rootView: RecordingHUDView(model: model).environment(\.liveWaveform, true))
        self.panel = panel
        startSpaceObserverIfNeeded()
        return panel
    }

    /// Level + collectionBehavior that let the pill join another app's native
    /// fullscreen Space. Re-applied on every show() — WindowServer can drop
    /// these when the frontmost Space changes under a fullscreen terminal.
    private func applyOverlayChrome(_ panel: NSPanel) {
        panel.level = Self.panelLevel
        panel.collectionBehavior = Self.behavior(.canJoinAllSpaces)
    }

    /// The pill's collection behavior, on all Spaces or moved to the active one.
    private static func behavior(_ spaces: NSWindow.CollectionBehavior) -> NSWindow.CollectionBehavior {
        var behavior: NSWindow.CollectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
        behavior.formUnion(spaces)
        if #available(macOS 13.0, *) {
            behavior.insert(.canJoinAllApplications)
        }
        return behavior
    }

    /// Order the pill in on the Space in front. When any app leaves full
    /// screen, macOS puts a window that was on all Spaces on one desktop only.
    /// The window still reports canJoinAllSpaces, so setting it again does
    /// nothing, and ordering it front shows it on that desktop alone: on the
    /// others the pill never appeared. Found off the active Space, it is moved
    /// here; the next show() asks for all Spaces again, which then takes.
    private func orderFront(_ panel: NSPanel) {
        panel.orderFrontRegardless()
        guard !panel.isOnActiveSpace else { return }
        panel.orderOut(nil)
        panel.collectionBehavior = Self.behavior(.moveToActiveSpace)
        panel.orderFrontRegardless()
    }

    private func startSpaceObserverIfNeeded() {
        guard spaceObserver == nil else { return }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refrontIfNeeded()
            }
        }
    }

    /// If we're mid-utterance and the user (or the host terminal) switched into
    /// a native fullscreen Space, pull the pill onto that Space again.
    private func refrontIfNeeded() {
        guard isVisible, let panel = panel else { return }
        applyOverlayChrome(panel)
        position(panel)
        orderFront(panel)
    }

    /// Center horizontally, sit a fixed margin above the Dock, on the screen with
    /// the focused window (NSScreen.main), falling back to the first screen.
    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let x = visible.midX - Self.size.width / 2
        let y = visible.minY + Self.bottomMargin
        panel.setFrame(NSRect(x: x, y: y, width: Self.size.width, height: Self.size.height),
                       display: true)
    }
}

// MARK: - Observable model

/// The pill's render state. Level history is a fixed ring (oldest→newest) so the
/// waveform scrolls as new samples push in; `level` is the EMA-smoothed latest
/// value that also drives the Reduce-Motion meter.
@MainActor
final class HUDModel: ObservableObject {
    static let barCount = 15

    @Published var phase: HUDPhase = .recording
    /// False while the pill is off screen: the view is then empty, so nothing
    /// left in the last phase (the breathing dots) keeps asking for frames.
    @Published var isShown = true
    @Published var mode: DictationMode = .dictate
    @Published var reduceMotion = false
    @Published var level: Float = 0
    @Published var history: [Float] = Array(repeating: 0, count: HUDModel.barCount)
    /// Momentary "I heard you, still busy" pulse (see RecordingHUDView).
    @Published var emphasized = false
    /// A1/A2 notice content (rendered only in the `.notice` phase).
    @Published var notice = HUDNotice(text: "", symbol: "exclamationmark.circle")
    /// Live preview (#26): already tail-truncated; empty = compact pill.
    @Published var preview = LivePreviewLine(settled: "", tentative: "")

    /// The preview as plain text; setting it makes all of it tentative.
    var previewText: String {
        get { preview.text }
        set { preview = LivePreviewLine(settled: "", tentative: newValue) }
    }

    var showsPreview: Bool { phase == .recording && !preview.isEmpty }

    private let smoothing: Float = 0.35   // how far each sample pulls the value

    func resetHistory() {
        history = Array(repeating: 0, count: HUDModel.barCount)
        level = 0
    }

    /// Push one 0…1 sample: exponential-smooth it, then scroll it into the ring.
    func push(level newLevel: Float) {
        let clamped = min(max(newLevel, 0), 1)
        level += (clamped - level) * smoothing
        var next = history
        next.removeFirst()
        next.append(level)
        history = next
    }
}

// MARK: - SwiftUI

/// OLIV brand olive for the HUD's live elements (waveform / meter / dots) —
/// the same green as the site, badge, and README demo GIF, replacing the
/// default (blue) accent. Dynamic: the print olive #57761F reads well on the
/// light vibrancy pill; dark mode gets the landing page's brighter #9DB24E so
/// bars don't go muddy on the dark material.
private extension NSColor {
    static let olivAccent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.616, green: 0.698, blue: 0.306, alpha: 1)  // #9DB24E
            : NSColor(calibratedRed: 0.341, green: 0.463, blue: 0.122, alpha: 1)  // #57761F
    }
}

private extension Color {
    static let olivAccent = Color(nsColor: .olivAccent)
}

/// Pill sizes. The canvas (the panel) fits the largest pill plus room for
/// its shadow; the pill is anchored bottom-centre inside it.
enum HUDLayout {
    static let compact = CGSize(width: 220, height: 56)
    /// Recording for Command mode or translation: the header says more.
    static let mode = CGSize(width: 304, height: 56)
    /// Two lines of 14 pt text with room for Thai marks above and below.
    static let preview = CGSize(width: 340, height: 88)
    static let canvasInset: CGFloat = 14
    static let canvas = CGSize(width: preview.width + 2 * canvasInset,
                               height: preview.height + 2 * canvasInset)

    /// nil for a notice: that pill is as large as its text, up to `preview`.
    static func size(phase: HUDPhase, mode dictation: DictationMode, showsPreview: Bool) -> CGSize? {
        switch phase {
        case .notice: return nil
        case .recording: return showsPreview ? preview : dictation == .dictate ? compact : mode
        case .warming, .processing: return compact
        }
    }
}

struct RecordingHUDView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        Group {
            if model.isShown {
                let size = HUDLayout.size(phase: model.phase, mode: model.mode, showsPreview: model.showsPreview)
                content
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(width: size?.width, height: size?.height)
                    .frame(minWidth: HUDLayout.compact.width, minHeight: HUDLayout.compact.height)
                    .background { chrome }
                    // Busy-press acknowledgement: a quick scale pulse when the user presses
                    // the hotkey while the previous utterance is still processing. The
                    // press is (correctly) not acted on — but silence read as "hotkey is
                    // broken" in real use, so the pill visibly reacts instead.
                    .scaleEffect(model.emphasized ? 1.07 : 1.0)
                    .animation(model.reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.55),
                               value: model.emphasized)
                    .animation(model.reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85),
                               value: model.showsPreview)
            }
        }
        .padding(HUDLayout.canvasInset)
        .frame(width: HUDLayout.canvas.width, height: HUDLayout.canvas.height, alignment: .bottom)
    }

    private var chrome: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.ultraThinMaterial)   // vibrancy — respects light/dark
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(model.emphasized ? 0.3 : 0.08))
            )
            .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .warming:
            ProcessingView(reduceMotion: model.reduceMotion, label: String(localized: "Getting the mic ready…"))
        case .recording:
            ListeningView(model: model)
        case .processing:
            ProcessingView(reduceMotion: model.reduceMotion, label: model.mode.processingLabel)
        case .notice:
            NoticeView(notice: model.notice)
        }
    }
}

/// Recording: what it listens for and a live waveform on top; the newest words
/// below, once there are any, in a fixed two-line area (older words drop off
/// the front, so the pill never changes size while held).
private struct ListeningView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text(verbatim: model.mode.listeningLabel)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(SettingsStyle.accent)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Group {
                    if model.reduceMotion {
                        LevelMeterView(level: CGFloat(model.level))
                    } else {
                        WaveformBarsView(history: model.history)
                    }
                }
                .frame(width: 88, height: 18)
                .accessibilityHidden(true)
            }
            if model.showsPreview {
                // Settled words solid; the newest, still-moving ones dimmer.
                (Text(model.preview.settled).foregroundStyle(.primary)
                    + Text(model.preview.tentative).foregroundStyle(.secondary))
                    .font(.system(size: 14, weight: .medium))
                    .lineSpacing(2)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

extension DictationMode {
    /// The pill's first line while the key is held: a mode is never a surprise.
    var listeningLabel: String {
        switch self {
        case .dictate: return String(localized: "Listening", comment: "Recording pill, while the key is held")
        case .translate: return String(localized: "Listening · Thai → English", comment: "Recording pill while translation is on")
        case .command: return String(localized: "Say what to change", comment: "Recording pill in Command mode, with text selected")
        }
    }
}

/// What happened, and what to do next.
private struct NoticeView: View {
    let notice: HUDNotice

    var body: some View {
        HStack(alignment: notice.title == nil ? .center : .firstTextBaseline, spacing: 9) {
            Image(systemName: notice.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(notice.title == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(WindowStyle.warning))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let title = notice.title {
                    Text(verbatim: title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WindowStyle.warning)
                }
                Text(verbatim: notice.text)
                    .font(.system(size: notice.title == nil ? 13 : 14, weight: .medium))
                    .foregroundStyle(.primary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Live waveform: symmetric-around-center bars whose heights are the scrolling
/// level history, each change eased over a moment so the bars glide.
///
/// On screen (`liveWaveform`) the bars are Core Animation layers. Eased by
/// SwiftUI, 27 views were laid out and committed at every display frame: about
/// 20% of a core while the key was held, and as much again in the window
/// server. Elsewhere (snapshots, which cannot host an AppKit view) SwiftUI
/// draws the same bars, still.
private struct WaveformBarsView: View {
    let history: [Float]
    @Environment(\.liveWaveform) private var live

    var body: some View {
        if live {
            WaveformLayers(history: history)
        } else {
            GeometryReader { geo in
                let barWidth = WaveformGeometry.barWidth(in: geo.size.width, count: history.count)
                HStack(alignment: .center, spacing: WaveformGeometry.spacing) {
                    ForEach(0..<history.count, id: \.self) { i in
                        Capsule()
                            .fill(Color.olivAccent)
                            .frame(width: barWidth,
                                   height: WaveformGeometry.barHeight(history[i], in: geo.size.height))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }
}

private struct LiveWaveformKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The waveform is on screen, in a window: draw it with Core Animation.
    var liveWaveform: Bool {
        get { self[LiveWaveformKey.self] }
        set { self[LiveWaveformKey.self] = newValue }
    }
}

/// Where the waveform's bars go. Both drawings share it; the layers also need
/// the pixel rounding SwiftUI's layout does by itself.
enum WaveformGeometry {
    static let spacing: CGFloat = 3
    static let minHeight: CGFloat = 3
    /// The glide: SwiftUI's `.easeOut(duration: 0.09)`, which the bars had.
    static let glide: CFTimeInterval = 0.09

    static func barWidth(in width: CGFloat, count: Int) -> CGFloat {
        max(2, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    static func barHeight(_ level: Float, in height: CGFloat) -> CGFloat {
        minHeight + CGFloat(max(0, min(1, level))) * (height - minHeight)
    }

    /// One frame per level, left to right, centred in `size`, every edge on a
    /// pixel of a `scale`x display, so the bars are as crisp as SwiftUI's.
    static func frames(levels: [Float], in size: CGSize, scale: CGFloat) -> [CGRect] {
        let count = levels.count
        guard count > 0, size.width > 0, size.height > 0, scale > 0 else { return [] }
        let width = barWidth(in: size.width, count: count)
        let pitch = width + spacing
        let origin = (size.width - (width * CGFloat(count) + spacing * CGFloat(count - 1))) / 2
        let pixel = { (value: CGFloat) in (value * scale).rounded() / scale }
        let canvasPixels = (size.height * scale).rounded()
        return levels.enumerated().map { i, level in
            let left = pixel(origin + CGFloat(i) * pitch)
            let right = max(left + 1 / scale, pixel(origin + CGFloat(i) * pitch + width))
            // A whole number of pixels with the canvas's parity: centred, the
            // top and bottom edges then both fall on pixels.
            let wanted = barHeight(level, in: size.height) * scale
            var pixels = wanted.rounded()
            if (canvasPixels - pixels).truncatingRemainder(dividingBy: 2) != 0 {
                pixels += wanted >= pixels ? 1 : -1
            }
            let height = max(1, pixels) / scale
            return CGRect(x: left, y: (canvasPixels / scale - height) / 2, width: right - left, height: height)
        }
    }
}

private struct WaveformLayers: NSViewRepresentable {
    let history: [Float]

    func makeNSView(context: Context) -> WaveformLayerView { WaveformLayerView() }
    func updateNSView(_ view: WaveformLayerView, context: Context) { view.levels = history }
}

/// The waveform as one layer per bar. A new level sets each bar's height at
/// once and adds an ease-out from the old height on top, so a change that
/// arrives mid-glide blends in as SwiftUI's did. The render server plays
/// those at the display's rate; this process only acts when a level arrives.
final class WaveformLayerView: NSView {
    var levels: [Float] = [] {
        didSet { if levels != oldValue { placeBars(animated: true) } }
    }
    private(set) var bars: [CALayer] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not in a nib") }

    override var wantsUpdateLayer: Bool { true }

    /// Also runs when the appearance changes: the accent differs in dark mode.
    override func updateLayer() {
        let color = NSColor.olivAccent.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = color }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        placeBars(animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        placeBars(animated: false)
    }

    private func placeBars(animated: Bool) {
        guard let host = layer else { return }
        let frames = WaveformGeometry.frames(levels: levels, in: bounds.size,
                                             scale: window?.backingScaleFactor ?? 2)
        var animated = animated
        if bars.count != frames.count {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = frames.map { _ in CALayer() }
            bars.forEach(host.addSublayer)
            needsDisplay = true   // colours them, in updateLayer()
            animated = false      // nothing to glide from
        }
        for (bar, frame) in zip(bars, frames) {
            let radius = min(frame.width, frame.height) / 2
            let was = (height: bar.bounds.height, radius: bar.cornerRadius)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.frame = frame
            bar.cornerRadius = radius
            CATransaction.commit()
            guard animated else { continue }
            glide(bar, "bounds.size.height", from: was.height - frame.height)
            glide(bar, "cornerRadius", from: was.radius - radius)
        }
    }

    /// Ease `keyPath` from `offset` away back to its new value, on top of
    /// whatever glides are still running.
    private func glide(_ bar: CALayer, _ keyPath: String, from offset: CGFloat) {
        guard offset != 0 else { return }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = offset
        animation.toValue = 0
        animation.isAdditive = true
        animation.duration = WaveformGeometry.glide
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        bar.add(animation, forKey: nil)
    }
}

/// Reduce-Motion fallback: a static-scale horizontal meter (data, not motion).
private struct LevelMeterView: View {
    let level: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.fill")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.15))
                    Capsule().fill(Color.olivAccent)
                        .frame(width: max(4, geo.size.width * max(0, min(1, level))))
                }
            }
            .frame(height: 6)
        }
    }
}

/// Indeterminate state: calm breathing dots (or a static glyph under Reduce
/// Motion) plus a short label. Shared by `processing` ("Writing it down…") and
/// `warming` ("Getting the mic ready…") — no progress is known in either.
private struct ProcessingView: View {
    let reduceMotion: Bool
    /// Already in the user's language.
    let label: String

    var body: some View {
        HStack(spacing: 10) {
            if reduceMotion {
                Image(systemName: "waveform").foregroundStyle(.secondary)
            } else {
                BreathingDots()
            }
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct BreathingDots: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Color.olivAccent)
                        .frame(width: 7, height: 7)
                        .opacity(opacity(t: t, index: i))
                }
            }
        }
    }

    private func opacity(t: Double, index: Int) -> Double {
        let phase = t * 2.2 - Double(index) * 0.5
        return 0.35 + 0.45 * (0.5 + 0.5 * sin(phase))
    }
}
