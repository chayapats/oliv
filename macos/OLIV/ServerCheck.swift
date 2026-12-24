import Foundation

extension OLIVSettings {
    /// The server dictation runs on, or nil while it runs on this Mac. What
    /// may leave the Mac is decided by this, not by a server being saved.
    var serverInUse: OLIVAPIConfiguration? { usesOLIVAPI ? olivAPIConfiguration : nil }

    /// Dictate on this server from now on. Off in between, so that no old key
    /// is ever paired with a new address.
    func useServer(url: String, key: String) {
        // Tested again: nothing to change, and someone may be speaking to it.
        if olivAPIEnabled, place == .server, olivAPIURL == url, olivAPIKey == key { return }
        olivAPIEnabled = false
        olivAPIURL = url
        olivAPIKey = key
        olivAPIEnabled = true
        place = .server
    }

    /// Back to this Mac, and the address and key are gone from it.
    func forgetServer() {
        place = .thisMac
        olivAPIEnabled = false
        olivAPIKey = ""
        olivAPIURL = OLIVAPIConfiguration.defaultURL
        olivAPITimeout = Int(OLIVAPIConfiguration.defaultTimeout)
    }
}

/// The address people type or paste, made into the one the app uses.
enum ServerAddress {
    /// Adds what is left out (https://, or http:// for this Mac and private
    /// networks) and takes off a path copied along from a guide.
    static func clean(_ typed: String) -> String {
        var address = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return "" }
        if !address.contains("://") {
            let host = URLComponents(string: "http://" + address)?.host ?? ""
            address = (OLIVAPIConfiguration.isPrivate(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
                       ? "http://" : "https://") + address
        }
        if let route = address.range(of: #"/(v1(/[a-z]*)*|health)/*$"#, options: .regularExpression) {
            address.removeSubrange(route)
        }
        while address.hasSuffix("/"), !address.hasSuffix("://") { address.removeLast() }
        return address
    }
}

/// What a test of a server found out.
struct ServerReport: Equatable {
    let host: String
    /// False on a server from before the word list: it has nothing a key could
    /// be tried on without sending sound.
    var keyChecked = true
    /// The longest recording it takes.
    var maxSeconds: TimeInterval = OLIVAPIClient.maxCaptureSeconds
}

/// Why a server cannot be used, and what to do about it.
struct ServerProblem: Error, Equatable {
    let what: String
    var next: String? = nil

    init(what: String, next: String? = nil) {
        self.what = what
        self.next = next
    }

    init(_ error: Error) {
        let error = error as? OLIVAPIError ?? .network
        what = error.errorDescription ?? ""
        switch error {
        case .offline:
            next = String(localized: "Connect to the internet, then test again.")
        case .localNetwork:
            next = String(localized: "Check that this Mac is on the same network, and that OLIV is switched on in \(SystemPath.localNetwork.text()).")
        case .hostNotFound:
            next = String(localized: "Check the spelling of the address.")
        case .refused:
            next = String(localized: "Check the address and the number after the colon, and that the server is running.")
        case .noAnswer, .timeout:
            next = String(localized: "Check the address, and that the server is switched on. It may also be behind a firewall or a VPN.")
        case .certificate:
            next = String(localized: "Check this Mac’s date and time. If they are right, whoever runs the server has to renew the certificate.")
        case .invalidReply, .responseTooLarge, .http(404), .http(405):
            next = String(localized: "Check the address: something is there, but it doesn’t look like an OLIV server.")
        case .http(401):
            next = String(localized: "Copy the key again, or ask whoever runs the server for a new one.")
        case .http(403):
            next = String(localized: "Ask whoever runs the server for a key that may dictate.")
        case .network, .http, .cooldown, .busy:
            next = String(localized: "Test again in a minute. If it stays like this, ask whoever runs the server.")
        default:
            next = nil   // the message says it all
        }
    }
}

/// Tries a server without sending sound or words. The key goes out only after
/// the address has answered like an OLIV server.
struct ServerCheck {
    var transport: OLIVAPITransport = OLIVAPIURLSessionTransport()
    /// A test must not take as long as a dictation may.
    var timeout: TimeInterval = 15

    func run(address: String, key: String) async -> Result<ServerReport, ServerProblem> {
        do {
            let configuration = try OLIVAPIConfiguration(url: address, apiKey: key, timeout: timeout)
            let client = OLIVAPIClient(configuration: configuration, transport: transport)
            do { try await client.health() }
            catch OLIVAPIError.timeout { throw OLIVAPIError.noAnswer }
            do {
                _ = try await client.dictionary(ops: nil)
                return .success(ServerReport(host: configuration.host))
            } catch OLIVAPIError.unsupported {
                return .success(ServerReport(host: configuration.host, keyChecked: false))
            }
        } catch {
            return .failure(ServerProblem(error))
        }
    }
}

/// The server part of the settings: what is typed, and what the test said.
/// Nothing typed here is used, or leaves the Mac, before the button is pressed.
@MainActor
final class ServerForm: ObservableObject {
    enum State: Equatable {
        case idle, testing
        case failed(ServerProblem)
        case passed(ServerReport)
    }

    /// The row that is open. The server is in use only once its test passed
    /// (`OLIVSettings.place`).
    @Published private(set) var choice: DictationPlace = .thisMac
    @Published var address = "" { didSet { if address != oldValue { forgetResult() } } }
    @Published var key = "" { didSet { if key != oldValue { forgetResult() } } }
    @Published private(set) var state: State = .idle

    private let check: (String, String) async -> Result<ServerReport, ServerProblem>
    private var test: Task<Void, Never>?

    /// `opens`: the row to show first, whatever is in use. `state` and `typed`
    /// (which opens the server row) are for screenshots.
    init(opens: DictationPlace? = nil, state: State = .idle, typed: (address: String, key: String)? = nil,
         check: @escaping (String, String) async -> Result<ServerReport, ServerProblem> = {
             await ServerCheck().run(address: $0, key: $1)
         }) {
        self.check = check
        self.state = state
        self.typed = typed
        self.opens = opens
        if let opens { choice = opens }
    }
    private let typed: (address: String, key: String)?
    private var opens: DictationPlace?

    /// Show what is saved.
    func load(_ settings: OLIVSettings) {
        let shown = state
        choice = opens ?? (typed == nil ? settings.place : .server)
        opens = nil
        address = typed?.address ?? settings.olivAPIURL
        key = typed?.key ?? settings.olivAPIKey
        state = shown
    }

    func choose(_ place: DictationPlace, _ settings: OLIVSettings) {
        choice = place
        guard place == .thisMac else { return }
        // Back to this Mac needs no test, and stops one that is running.
        forgetResult()
        settings.place = .thisMac
    }

    /// What is typed is the server dictation runs on.
    func isInUse(_ settings: OLIVSettings) -> Bool {
        guard let server = settings.serverInUse else { return false }
        return server.baseURL.absoluteString == ServerAddress.clean(address) && server.apiKey == key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testAndUse(_ settings: OLIVSettings) {
        test?.cancel()
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        address = ServerAddress.clean(address)
        let address = address
        guard !address.isEmpty, !key.isEmpty else {
            state = .failed(ServerProblem(what: address.isEmpty ? String(localized: "Type the server’s address first.")
                                                                : String(localized: "Paste your key first.")))
            return
        }
        state = .testing
        test = Task { [weak self, check] in
            let result = await check(address, key)
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .success(let report):
                self.state = .passed(report)
                settings.useServer(url: address, key: key)
            case .failure(let problem):
                self.state = .failed(problem)
            }
        }
    }

    func remove(_ settings: OLIVSettings) {
        settings.forgetServer()
        load(settings)
        forgetResult()
    }

    private func forgetResult() {
        test?.cancel()
        test = nil
        state = .idle
    }
}
