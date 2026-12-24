import Foundation

/// What the app knows and remembers about working with a server, beside the
/// address and key in `OLIVSettings`.
@MainActor
final class ServerLink: ObservableObject {
    static let shared = ServerLink()
    static let thisMacHelpsKey = "oliv.api.thisMacHelps"

    /// When the server can't do it, this Mac does, if the model is here. Off
    /// until the user turns it on. Only ever in this direction: what is spoken
    /// for this Mac never goes to a server.
    @Published var thisMacHelps: Bool {
        didSet { defaults.set(thisMacHelps, forKey: Self.thisMacHelpsKey) }
    }
    /// One dictation at a time, and the pauses servers ask for.
    let requests: OLIVAPIRequestState
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        thisMacHelps = defaults.bool(forKey: Self.thisMacHelpsKey)
        requests = defaults === UserDefaults.standard ? .shared : OLIVAPIRequestState(defaults: defaults)
    }
}
