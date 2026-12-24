// Persisted voice-editing settings (Command mode #23, translation #24).
// Kept out of OLIVSettings so the feature stays self-contained; same
// UserDefaults "oliv." namespace and the same live-apply contract: every
// change is written at once and announced through `onChange`.
//
// Both features are OFF by default.

import Foundation

@MainActor
final class VoiceEditSettings: ObservableObject {
    static let shared = VoiceEditSettings()

    enum Key {
        static let commandEnabled = "oliv.commandMode.enabled"
        static let commandHotkey = "oliv.commandMode.hotkey"          // HotkeyChord.id
        static let translateSecondary = "oliv.translation.secondary"  // Bool
        static let translationApps = "oliv.translation.apps"          // [String] lowercased bundle ids
        static let translationChosenKey = "oliv.translation.chosenKey" // HotkeyChord.id `setTranslation` picked
    }

    /// Right Command: a modifier most people never hold alone, and distinct
    /// from the Right Option push-to-talk default.
    static let defaultCommandChordID = HotkeyKey.rightCommand.id

    /// Changing text by voice (Command mode) is left out for now: no page
    /// offers it, and a switch left on by a test build does nothing.
    static let offersCommandMode = false

    private let defaults: UserDefaults
    var onChange: (() -> Void)?

    @Published var commandEnabled: Bool {
        didSet { defaults.set(commandEnabled, forKey: Key.commandEnabled); onChange?() }
    }
    @Published var commandHotkeyID: String {
        didSet { defaults.set(commandHotkeyID, forKey: Key.commandHotkey); onChange?() }
    }
    @Published var translateWithSecondary: Bool {
        didSet { defaults.set(translateWithSecondary, forKey: Key.translateSecondary); onChange?() }
    }
    @Published var translationApps: Set<String> {
        didSet { defaults.set(translationApps.sorted(), forKey: Key.translationApps); onChange?() }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        commandEnabled = defaults.bool(forKey: Key.commandEnabled)
        commandHotkeyID = defaults.string(forKey: Key.commandHotkey) ?? Self.defaultCommandChordID
        translateWithSecondary = defaults.bool(forKey: Key.translateSecondary)
        let apps = defaults.array(forKey: Key.translationApps) as? [String] ?? []
        translationApps = Set(apps.map { $0.lowercased() })
    }

    /// The second key `setTranslation` picked, while it is on.
    fileprivate(set) var chosenSecondKeyID: String? {
        get { defaults.string(forKey: Key.translationChosenKey) }
        set { defaults.set(newValue, forKey: Key.translationChosenKey) }
    }

    var commandChord: HotkeyChord? { HotkeyChord.resolveOptional(commandHotkeyID) }

    /// What the controller applies.
    var configuration: VoiceEditConfiguration {
        VoiceEditConfiguration(commandChord: Self.offersCommandMode && commandEnabled ? commandChord : nil,
                               translateWithSecondary: translateWithSecondary,
                               translationApps: translationApps)
    }

    func addTranslationApp(_ bundleID: String) {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return }
        translationApps.insert(id)
    }

    func removeTranslationApp(_ bundleID: String) {
        translationApps.remove(bundleID.lowercased())
    }
}

// MARK: - The "speak Thai, type English" switch

extension VoiceEditSettings {
    /// Second keys to start with: two keys beside each other, held together,
    /// that OLIV does not use yet.
    static let secondKeySuggestions = [
        HotkeyChord(keys: [.modifierKey(keyCode: 0x3B), .modifierKey(keyCode: 0x3A)]),  // left ⌃ + ⌥
        HotkeyChord(keys: [.modifierKey(keyCode: 0x3B), .modifierKey(keyCode: 0x37)]),  // left ⌃ + ⌘
        HotkeyChord(key: .rightControl),
    ]

    /// The first suggestion that neither contains nor is contained in a key in use.
    static func suggestedSecondKey(avoiding used: [HotkeyChord]) -> HotkeyChord? {
        secondKeySuggestions.first { key in !used.contains { VoiceEditPolicy.overlaps(key, $0) } }
    }

    /// The key `setTranslation` would pick now.
    func keyForTranslation(in settings: OLIVSettings) -> HotkeyChord? {
        Self.suggestedSecondKey(avoiding: [settings.hotkeyChord, settings.undoHotkeyChord, configuration.commandChord]
            .compactMap { $0 })
    }

    /// One click turns translation on: without a second key it picks one. A key
    /// it picked goes away with the switch; a key the user chose stays.
    func setTranslation(_ on: Bool, in settings: OLIVSettings) {
        if on, settings.hotkeySecondaryChord == nil {
            if let key = keyForTranslation(in: settings) {
                settings.hotkeySecondaryID = key.id
                chosenSecondKeyID = key.id
            }
        } else if !on, let chosen = chosenSecondKeyID {
            if settings.hotkeySecondaryID == chosen { settings.hotkeySecondaryID = "" }
            chosenSecondKeyID = nil
        }
        translateWithSecondary = on
    }
}
