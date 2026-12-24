import Foundation

/// Remember a failed AEC route across launches. Device and OS changes get a
/// fresh attempt; toggling echo cancellation explicitly clears the failures.
/// No audio, transcript, or credentials are retained.
///
/// On macOS 27 there is no first attempt either. Every build tried (27.2 to
/// 27.2.1) took 1.5–2 s to open the voice unit, which then delivered nothing, so
/// the plain microphone ran 2.7–3.4 s after the key went down: a new user's
/// whole first sentence. There the switch in Settings, off and on again, is what
/// asks for an attempt.
final class VoiceProcessingFailures {
    static let defaultsKey = "oliv.audio.failedVoiceRoutes"
    static let askedKey = "oliv.audio.voiceUnitAskedFor"
    private let defaults: UserDefaults?
    private var routes: [String]
    private var asked: Bool
    private let failsHere: Bool

    init(defaults: UserDefaults? = nil,
         macOS: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
        self.defaults = defaults
        failsHere = macOS >= 27
        routes = defaults?.stringArray(forKey: Self.defaultsKey) ?? []
        asked = defaults?.bool(forKey: Self.askedKey) ?? false
    }

    static func route(inputUID: String, outputUID: String,
                      system: String = ProcessInfo.processInfo.operatingSystemVersionString) -> String {
        // Length-prefix fields so even unusual device UIDs cannot collide.
        [system, inputUID, outputUID].map { "\($0.utf8.count):\($0)" }.joined()
    }

    func contains(_ route: String) -> Bool { (failsHere && !asked) || routes.contains(route) }

    func remember(_ route: String) {
        routes.removeAll { $0 == route }
        routes.append(route)
        routes = Array(routes.suffix(16))
        defaults?.set(routes, forKey: Self.defaultsKey)
    }

    /// The user's "try again".
    func reset() {
        routes.removeAll()
        asked = true
        defaults?.removeObject(forKey: Self.defaultsKey)
        defaults?.set(true, forKey: Self.askedKey)
    }
}
