// Permission status + prompts for the three grants OLIV's pipeline needs
// (W3-T4 onboarding). Ported grant-for-grant from the Wave-1/2 preflights:
//
//   Microphone       AVCaptureDevice.authorizationStatus/requestAccess(.audio)
//                    — the mic tap (AudioCapture) can't record without it.
//   Input Monitoring CGPreflightListenEventAccess/CGRequestListenEventAccess
//                    — the push-to-talk CGEventTap (HotkeyMonitor) receives no
//                    events without it (app.hotkey.check_event_access()).
//   Accessibility    CGPreflightPostEventAccess/CGRequestPostEventAccess
//                    — synthesizing Cmd+V to paste (TextInjector) needs it
//                    (app.inject's post gate).
//
// The preflight calls NEVER prompt; the request calls prompt once and register
// the app in the relevant System Settings list. None of this can crash the app:
// a missing grant just gates that stage, and onboarding explains what's left.

import AppKit
import AVFoundation
import CoreGraphics
import Foundation

/// Tri-state for a permission. Input Monitoring / Accessibility only expose
/// granted-or-not via preflight, so they never surface `.notDetermined` on the
/// read side; Microphone does.
enum PermissionStatus: Equatable {
    case granted
    case denied
    case notDetermined

    var isGranted: Bool { self == .granted }
}

/// Which permission a row/deep-link refers to.
enum PermissionKind: String, CaseIterable, Identifiable {
    case microphone
    case inputMonitoring
    case accessibility

    var id: String { rawValue }

    /// The order to ask in. Input Monitoring comes last, because macOS wants
    /// OLIV opened again for it: one restart then does for all of them.
    static let firstRunOrder: [PermissionKind] = [.microphone, .accessibility, .inputMonitoring]

    /// Given in System Settings, and only seen by an OLIV that starts after it.
    static let switches: Set<PermissionKind> = [.accessibility, .inputMonitoring]

    /// The name of its list as System Settings shows it on this Mac: the one to
    /// look for, also when OLIV is in the other language.
    func titleInSettings() -> String { SettingsNames.list(self) ?? titleInSettings(.ofMacOS) }

    /// What the list is called in most versions of macOS.
    func titleInSettings(_ language: AppLanguage) -> String {
        switch self {
        case .microphone: return language.text("Microphone")
        case .inputMonitoring: return language.text("Input Monitoring")
        case .accessibility: return language.text("Accessibility")
        }
    }

    /// What OLIV does with it, in plain words.
    var why: String {
        switch self {
        case .microphone: return String(localized: "Hear you while you hold the key")
        case .inputMonitoring: return String(localized: "Know when you press the key")
        case .accessibility: return String(localized: "Type into the app you’re using")
        }
    }

    /// Deep link to the exact Privacy pane in System Settings.
    var settingsURL: URL {
        let anchor: String
        switch self {
        case .microphone: anchor = "Privacy_Microphone"
        case .inputMonitoring: anchor = "Privacy_ListenEvent"
        case .accessibility: anchor = "Privacy_Accessibility"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

/// How permissions are read. Tests bring their own.
struct PermissionAccess {
    /// What this process sees. It keeps the first "no" it got for a switch in
    /// System Settings, also after the switch is on.
    var mine: @MainActor () -> [PermissionKind: PermissionStatus]
    /// Which switches are on for an OLIV that starts now. nil: could not look.
    var now: @MainActor (@escaping @MainActor (Set<PermissionKind>?) -> Void) -> Void

    static let macOS = PermissionAccess(
        mine: {
            [.microphone: microphoneStatus(),
             .inputMonitoring: CGPreflightListenEventAccess() ? .granted : .denied,
             .accessibility: CGPreflightPostEventAccess() ? .granted : .denied]
        },
        now: PermissionProbe.look)

    private static func microphoneStatus() -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied   // .denied / .restricted
        }
    }
}

/// OLIV started once more, only to say which switches are on.
enum PermissionProbe {
    static let argument = "--permissions"

    static var answer: String {
        [(PermissionKind.inputMonitoring, CGPreflightListenEventAccess()), (.accessibility, CGPreflightPostEventAccess())]
            .filter(\.1).map(\.0.rawValue).joined(separator: " ") + "\n"
    }

    static func read(_ answer: String) -> Set<PermissionKind> {
        Set(answer.split(whereSeparator: \.isWhitespace).compactMap { PermissionKind(rawValue: String($0)) })
    }

    @MainActor static func look(_ done: @escaping @MainActor (Set<PermissionKind>?) -> Void) {
        let child = Process(), pipe = Pipe()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [argument]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { child in
            let answer = child.terminationStatus == 0
                ? String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8).map(read) : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { done(answer) } }
        }
        do { try child.run() } catch { done(nil) }
    }
}

/// Live permission state. Polled every second while the window is open (the
/// view drives `refresh()` off a timer), so a switch in System Settings shows
/// here at once. For OLIV to use what it was given, it opens itself again
/// when nothing is missing any more (`reopening`).
@MainActor
final class PermissionsModel: ObservableObject {
    @Published private(set) var microphone: PermissionStatus = .notDetermined
    @Published private(set) var inputMonitoring: PermissionStatus = .denied
    @Published private(set) var accessibility: PermissionStatus = .denied
    /// The user pressed "Allow" for these before, in this run or an earlier one.
    @Published private(set) var asked: Set<PermissionKind> = []
    /// Everything is given, and OLIV opens itself again in a moment.
    @Published private(set) var reopening = false
    /// Opens OLIV again. Says no while something would be lost by it.
    var reopen: () -> Bool = { false }

    static let askedKey = "oliv.askedPermissions"
    /// What the last OLIV opened itself again for. If this one still does not
    /// see it, another restart would not help either.
    static let reopenedKey = "oliv.reopenedForPermissions"

    private let access: PermissionAccess
    private let defaults: UserDefaults
    private var isFixed = false
    /// Switches that were on when this process started.
    private var atStart: Set<PermissionKind> = []
    private let reopenedFor: Set<PermissionKind>
    /// On, says an OLIV that has just started.
    private var on: Set<PermissionKind> = []
    private var looking = false
    private var lastLook = Date.distantPast
    private var reopens: Task<Void, Never>?
    /// Between two looks, and before OLIV opens again. macOS offers "Quit &
    /// Reopen" itself after Input Monitoring: whoever wants to press that can.
    private let every: TimeInterval
    private let pause: TimeInterval

    init(access: PermissionAccess = .macOS, defaults: UserDefaults = .standard, every: TimeInterval = 1.5,
         pause: TimeInterval = 5) {
        (self.access, self.defaults, self.every, self.pause) = (access, defaults, every, pause)
        reopenedFor = Self.kinds(defaults, Self.reopenedKey)
        defaults.removeObject(forKey: Self.reopenedKey)
        asked = Self.kinds(defaults, Self.askedKey)
        // An older OLIV has asked already, and macOS shows its question once.
        if let run = defaults.string(forKey: LaunchHistory.firstRunKey), run != "new" { asked.formUnion(PermissionKind.switches) }
        let mine = access.mine()
        atStart = PermissionKind.switches.filter { mine[$0] == .granted }
        refresh()
    }

    /// A fixed state that nothing changes, for screenshots and tests.
    init(microphone: PermissionStatus, inputMonitoring: PermissionStatus, accessibility: PermissionStatus,
         asked: Set<PermissionKind> = [], reopening: Bool = false) {
        (access, defaults, every, pause, reopenedFor) = (.macOS, .standard, 1.5, 5, [])
        (self.microphone, self.inputMonitoring, self.accessibility) = (microphone, inputMonitoring, accessibility)
        (self.asked, self.reopening) = (asked, reopening)
        isFixed = true
    }

    private static func kinds(_ defaults: UserDefaults, _ key: String) -> Set<PermissionKind> {
        Set((defaults.stringArray(forKey: key) ?? []).compactMap(PermissionKind.init(rawValue:)))
    }

    /// Not given yet.
    var missing: [PermissionKind] { PermissionKind.allCases.filter { !status(for: $0).isGranted } }

    /// The one to ask for now.
    var next: PermissionKind? { PermissionKind.firstRunOrder.first { !status(for: $0).isGranted } }

    /// All three are given and this OLIV can use them.
    var allGranted: Bool { missing.isEmpty && !reopening }

    func status(for kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .microphone: return microphone
        case .inputMonitoring: return inputMonitoring
        case .accessibility: return accessibility
        }
    }

    /// Re-read all three (never prompts). Cheap; safe to call on a timer, and
    /// it only publishes a change, so an open window is not redrawn each time.
    func refresh() {
        guard !isFixed else { return }
        let mine = access.mine()
        func status(_ kind: PermissionKind) -> PermissionStatus {
            on.contains(kind) && !reopenedFor.contains(kind) ? .granted : mine[kind] ?? .denied
        }
        if microphone != status(.microphone) { microphone = status(.microphone) }
        if inputMonitoring != status(.inputMonitoring) { inputMonitoring = status(.inputMonitoring) }
        if accessibility != status(.accessibility) { accessibility = status(.accessibility) }

        if !looking, -lastLook.timeIntervalSinceNow >= every, PermissionKind.switches.contains(where: { mine[$0] != .granted }) {
            looking = true
            access.now { [weak self] on in
                guard let self else { return }
                (self.looking, self.lastLook) = (false, .now)
                if let on, on != self.on {
                    self.on = on
                    self.refresh()
                }
            }
        }
        let new = PermissionKind.switches.filter { self.status(for: $0).isGranted }.subtracting(atStart)
        let wanted = missing.isEmpty && !new.isEmpty
        if wanted != reopening {
            reopening = wanted
            reopens?.cancel()
            reopens = wanted ? Task { [weak self, pause] in
                // Not in the middle of a dictation: then a little later.
                repeat {
                    try? await Task.sleep(for: .seconds(pause))
                    // A switch can go off again after the wait and before this.
                    guard !Task.isCancelled else { return }
                } while self?.reopenNow() == false
            } : nil
        }
    }

    /// Open OLIV again now, for `reopening`. false: it could not be done.
    @discardableResult
    func reopenNow() -> Bool {
        defaults.set(PermissionKind.switches.subtracting(atStart).map(\.rawValue).sorted(), forKey: Self.reopenedKey)
        let done = reopen()
        if !done { defaults.removeObject(forKey: Self.reopenedKey) }
        return done
    }

    /// The "Allow" button. macOS shows its own question only once, and it has
    /// a button to System Settings; after that OLIV opens the page.
    func ask(for kind: PermissionKind) {
        let before = kind == .microphone ? microphone == .denied : asked.contains(kind)
        request(kind)
        if before { openSettings(for: kind) }
        guard asked.insert(kind).inserted, !isFixed else { return }
        defaults.set(asked.map(\.rawValue).sorted(), forKey: Self.askedKey)
    }

    /// Prompt for `kind`. Microphone shows the system dialog; the two switches
    /// ask macOS to prompt + register the app in the Settings list. After
    /// the async mic callback we refresh so the row updates.
    func request(_ kind: PermissionKind) {
        switch kind {
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
            refresh()
        case .accessibility:
            _ = CGRequestPostEventAccess()
            refresh()
        }
    }

    /// Open the exact Privacy pane so the user can flip the toggle.
    func openSettings(for kind: PermissionKind) {
        NSWorkspace.shared.open(kind.settingsURL)
    }
}
