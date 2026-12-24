import CryptoKit
import Darwin
import Foundation

struct OLIVAPIConfiguration: Equatable, CustomDebugStringConvertible, CustomReflectable {
    /// The URL prefilled in Settings. Source builds have none: the user enters
    /// the URL of their own (or their operator's) OLIV server with the API key.
    /// An operator's release build can bake one in (`OLIVDefaultAPIURL`).
    static let defaultURL = defaultURL(from: Bundle.main.infoDictionary)

    static func defaultURL(from info: [String: Any]?) -> String {
        (info?["OLIVDefaultAPIURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    static let defaultTimeout: TimeInterval = 120
    let baseURL: URL
    let apiKey: String
    let timeout: TimeInterval

    var debugDescription: String { "OLIVAPIConfiguration(key: [redacted])" }
    /// `dump`, `Mirror` and string interpolation never show the key either.
    var customMirror: Mirror { Mirror(self, children: ["key": "[redacted]"]) }

    /// The server's name as people know it, for "sound goes to …".
    var host: String { baseURL.host ?? "" }

    /// Stable, non-reversible identity of a server + key: what a cooldown, a
    /// synced dictionary and a server's answers belong to.
    var account: String {
        SHA256.hash(data: Data((baseURL.absoluteString + "\n" + apiKey).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    init(url: String, apiKey: String, timeout: TimeInterval = defaultTimeout) throws {
        guard !url.contains("\\"),
              !url.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0)
                  || CharacterSet.controlCharacters.contains($0) }),
              var parts = URLComponents(string: url),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let rawHost = parts.host, !rawHost.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port == nil || (1...65535).contains(parts.port!),
              url.lowercased().hasPrefix(scheme + "://") else { throw OLIVAPIError.invalidURL }
        parts.scheme = scheme
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = path
        guard let normalized = parts.url, let normalizedHost = normalized.host else { throw OLIVAPIError.invalidURL }
        // Foundation accepts malformed DNS labels; validate its IDNA-normalized
        // hostname before offering the provider in Settings.
        let host = normalizedHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard Self.validHost(host) else { throw OLIVAPIError.invalidURL }
        if scheme == "http", !Self.isPrivate(host) { throw OLIVAPIError.insecureURL }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw OLIVAPIError.invalidKey
        }
        guard timeout.isFinite, (10...180).contains(timeout), timeout.rounded() == timeout else {
            throw OLIVAPIError.invalidTimeout
        }
        self.baseURL = normalized
        self.apiKey = key
        self.timeout = timeout
    }

    private static func ipv6Address(_ host: String) -> in6_addr? {
        var address = in6_addr()
        return host.withCString { inet_pton(AF_INET6, $0, &address) } == 1 ? address : nil
    }

    private static func validHost(_ host: String) -> Bool {
        if host.contains(":") { return ipv6Address(host) != nil }
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
        }
    }

    /// This Mac or a private network (Tailscale's 100.64/10 included), where
    /// plain HTTP is allowed. Info.plist's NSAppTransportSecurity says the same.
    static func isPrivate(_ host: String) -> Bool {
        if host == "localhost" { return true }
        if var address = ipv6Address(host) {
            return withUnsafeBytes(of: &address) { bytes in
                bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
            }
        }
        let fields = host.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return false }
        let octets = fields.compactMap { field -> Int? in
            guard !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }),
                  let n = Int(field), (0...255).contains(n), String(n) == field else { return nil }
            return n
        }
        guard octets.count == 4 else { return false }
        return octets[0] == 127 || octets[0] == 10
            || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 100 && (64...127).contains(octets[1]))
    }
}

/// Client-owned messages only: never interpolate keys, URLs, bodies or NSError.
enum OLIVAPIError: Error, LocalizedError {
    case invalidURL, insecureURL, invalidKey, invalidTimeout, emptyAudio, audioTooLong
    case requestTooLarge, responseTooLarge, invalidReply, redirect, cancelled, busy
    case unsupported
    /// A server is the place, but its address or key is not there.
    case notSetUp
    /// The server was reached and did not finish in time.
    case timeout
    /// The connection broke while the request was out.
    case network
    /// It was never reached: no internet, the local network is not allowed or
    /// not there, no such host, nothing listening, no answer, a certificate
    /// macOS does not trust.
    case offline, localNetwork, hostNotFound, refused, noAnswer, certificate
    case http(Int)
    case cooldown(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return String(localized: "That isn’t a server address. It looks like https://oliv.example.com.")
        case .insecureURL: return String(localized: "The address has to start with https://. Plain http:// works only for this Mac and private networks.")
        case .invalidKey: return String(localized: "That isn’t a key. Paste it again, without spaces.")
        case .invalidTimeout: return String(localized: "Check the server settings.")
        case .emptyAudio: return String(localized: "No sound was recorded.")
        case .audioTooLong, .requestTooLarge, .http(413):
            return String(localized: "The recording is too long for the server.")
        case .invalidReply, .responseTooLarge:
            return String(localized: "The server’s answer isn’t one OLIV understands.")
        case .redirect: return String(localized: "The address leads to another one. Use the final address.")
        case .timeout: return String(localized: "The server took too long.")
        case .network: return String(localized: "The connection to the server was cut.")
        case .offline: return String(localized: "There is no internet connection.")
        case .localNetwork: return String(localized: "The server can’t be reached on the local network.")
        case .hostNotFound: return String(localized: "There is no server at this address.")
        case .refused: return String(localized: "Nothing is running at this address.")
        case .noAnswer: return String(localized: "The server doesn’t answer.")
        case .certificate: return String(localized: "The server’s security certificate isn’t trusted.")
        case .cancelled: return String(localized: "Stopped.")
        case .busy: return String(localized: "The last recording is still on its way.")
        case .notSetUp: return String(localized: "The server isn’t set up yet.")
        case .unsupported: return String(localized: "This OLIV server can’t keep your words yet.")
        case .cooldown(let seconds):
            return String(localized: "The server asked for a pause. Try again in \(Self.wholeSeconds(seconds)) seconds.")
        case .http(401): return String(localized: "The server doesn’t accept this key.")
        case .http(403): return String(localized: "This key isn’t allowed to dictate.")
        case .http(400), .http(415): return String(localized: "The server couldn’t read the recording.")
        case .http(408): return String(localized: "Sending the recording took too long.")
        case .http(429): return String(localized: "The key has reached its limit, or is in use somewhere else.")
        case .http(503): return String(localized: "The server isn’t ready right now.")
        case .http: return String(localized: "The server couldn’t finish.")
        }
    }

    /// A few words for the recording pill, before what became of the words.
    var brief: String {
        switch self {
        case .offline: return String(localized: "No internet.")
        case .localNetwork, .hostNotFound, .refused, .noAnswer, .network, .certificate, .redirect, .insecureURL,
             .invalidURL:
            return String(localized: "Can’t reach the server.")
        case .timeout, .http(504), .http(408): return String(localized: "The server took too long.")
        case .invalidKey, .http(401), .http(403): return String(localized: "The server refused the key.")
        case .http(429), .cooldown, .busy: return String(localized: "The server needs a pause.")
        case .http(503): return String(localized: "The server isn’t ready right now.")
        case .notSetUp: return String(localized: "The server isn’t set up yet.")
        default: return String(localized: "The server couldn’t finish.")
        }
    }

    /// The request never reached a server that could have worked on it, so
    /// sending the same thing again once cannot do it twice.
    var neverArrived: Bool { if case .refused = self { return true } else { return false } }

    /// What a failed connection means, in the terms above. `sent`: the upload
    /// had begun, so the server was there.
    static func connection(_ code: Int, host: String?, sent: Bool) -> OLIVAPIError {
        switch code {
        case NSURLErrorTimedOut: return sent ? .timeout : .noAnswer
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            // macOS says "offline" too when an app may not use the local network.
            return host.map(OLIVAPIConfiguration.isPrivate) == true ? .localNetwork : .offline
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return .hostNotFound
        case NSURLErrorCannotConnectToHost: return .refused
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: return .insecureURL
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired: return .certificate
        default: return .network
        }
    }

    /// A cooldown in whole seconds for a message, clamped: the deadline comes
    /// from the server's Retry-After, which can be any size.
    static func wholeSeconds(_ seconds: TimeInterval) -> Int {
        seconds.isFinite ? Int(min(max(ceil(seconds), 1), 999_999_999)) : 1
    }
}

/// Shared across provider instances/settings edits and persisted across relaunch.
/// Stores a deadline and whose it is (a hash of server + key); no credentials,
/// audio or transcripts.
final class OLIVAPIRequestState {
    static let shared = OLIVAPIRequestState()
    static let deadlineKey = "oliv.api.retryAfter"
    static let accountKey = "oliv.api.retryAccount"
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var busy = false

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Seconds `account` still has to wait. A pause one server asked for does
    /// not hold up another. (0.2.2 did not save whose it was: then it counts.)
    private func remaining(_ account: String, now: Date) -> TimeInterval {
        if let owner = defaults.string(forKey: Self.accountKey), owner != account { return 0 }
        return (defaults.object(forKey: Self.deadlineKey) as? Date)?.timeIntervalSince(now) ?? 0
    }

    func begin(account: String, now: Date) throws {
        lock.lock(); defer { lock.unlock() }
        let remaining = remaining(account, now: now)
        if remaining > 0 { throw OLIVAPIError.cooldown(remaining) }
        guard !busy else { throw OLIVAPIError.busy }
        busy = true
    }

    func end() { lock.lock(); busy = false; lock.unlock() }

    func postpone(account: String, until: Date, now: Date) {
        lock.lock(); defer { lock.unlock() }
        let previous = now.addingTimeInterval(remaining(account, now: now))
        defaults.set(max(previous, until), forKey: Self.deadlineKey)
        defaults.set(account, forKey: Self.accountKey)
    }
}

struct OLIVAPIHTTPReply {
    let response: HTTPURLResponse
    let data: Data
    /// All of the body arrived. An error page may be cut (see the transport).
    var complete = true
}

protocol OLIVAPITransport {
    func send(_ request: URLRequest, timeout: TimeInterval, limit: Int) async throws -> OLIVAPIHTTPReply
}

/// Default platform TLS verification, no cookie/credential/cache persistence,
/// no redirects, bounded response bytes and a deadline covering the whole request.
struct OLIVAPIURLSessionTransport: OLIVAPITransport {
    var protocolClasses: [AnyClass]? = nil  // URLProtocol seam for hermetic tests.
    /// An upload of which not one byte has left by then has found no server:
    /// macOS itself keeps trying for the whole request timeout.
    var connectTimeout: TimeInterval = 10

    func send(_ request: URLRequest, timeout: TimeInterval, limit: Int) async throws -> OLIVAPIHTTPReply {
        try await OLIVAPIRequestOperation(connectTimeout: connectTimeout)
            .send(request, timeout: timeout, limit: limit, protocolClasses: protocolClasses)
    }
}

private final class OLIVAPIRequestOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Of an error page, enough for the server's own `code`; and how long to
    /// wait for it once the status is known.
    private static let errorLimit = 16 * 1024
    private static let errorGrace: TimeInterval = 2

    private let connectTimeout: TimeInterval
    private let lock = NSLock()
    private var continuation: CheckedContinuation<OLIVAPIHTTPReply, Error>?
    private var result: Result<OLIVAPIHTTPReply, Error>?
    private var session: URLSession?
    private var deadline: DispatchWorkItem?
    private var response: HTTPURLResponse?
    private var body = Data()
    private var limit = 0
    private var bytesSent = false

    init(connectTimeout: TimeInterval) { self.connectTimeout = connectTimeout }

    func send(_ request: URLRequest, timeout: TimeInterval, limit: Int,
              protocolClasses: [AnyClass]?) async throws -> OLIVAPIHTTPReply {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result = result {
                    lock.unlock(); continuation.resume(with: result); return
                }
                self.continuation = continuation
                self.limit = limit
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = timeout
                configuration.timeoutIntervalForResource = timeout
                configuration.httpCookieStorage = nil
                configuration.urlCredentialStorage = nil
                configuration.urlCache = nil
                configuration.httpShouldSetCookies = false
                if let classes = protocolClasses { configuration.protocolClasses = classes }
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.dataTask(with: request)
                let deadline = DispatchWorkItem { [weak self] in self?.finish(.failure(OLIVAPIError.timeout)) }
                self.deadline = deadline
                lock.unlock()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
                if request.httpBody != nil, connectTimeout < timeout {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + connectTimeout) { [weak self] in
                        self?.giveUpIfNothingWasSent()
                    }
                }
                task.resume()
            }
        }, onCancel: { self.finish(.failure(OLIVAPIError.cancelled)) })
    }

    private func giveUpIfNothingWasSent() {
        lock.lock()
        let waiting = !bytesSent && response == nil
        lock.unlock()
        if waiting { finish(.failure(OLIVAPIError.noAnswer)) }
    }

    private func finish(_ result: Result<OLIVAPIHTTPReply, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        let deadline = self.deadline
        self.deadline = nil
        lock.unlock()
        deadline?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock(); self.bytesSent = true; lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(.failure(OLIVAPIError.redirect))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else {
            completionHandler(.cancel); finish(.failure(OLIVAPIError.invalidReply)); return
        }
        let failed = response.statusCode != 200
        lock.lock()
        self.response = response
        // An error page is only looked at for the server's own code: the
        // status counts even if the page is huge or never ends.
        if failed { limit = Self.errorLimit }
        let oversized = !failed && response.expectedContentLength > Int64(limit)
        lock.unlock()
        if failed {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.errorGrace) { [weak self] in
                self?.finishWithWhatArrived(complete: false)
            }
        }
        completionHandler(oversized ? .cancel : .allow)
        if oversized { finish(.failure(OLIVAPIError.responseTooLarge)) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let oversized = data.count > limit - body.count
        let failed = response.map { $0.statusCode != 200 } ?? false
        if !oversized { body.append(data) }
        lock.unlock()
        if oversized, failed { finishWithWhatArrived(complete: false) }
        else if oversized { finish(.failure(OLIVAPIError.responseTooLarge)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let failed = response.map { $0.statusCode != 200 } ?? false
        let sent = bytesSent || response != nil
        lock.unlock()
        if let error = error, !failed {
            finish(.failure(OLIVAPIError.connection((error as NSError).code,
                                                    host: task.originalRequest?.url?.host, sent: sent)))
            return
        }
        finishWithWhatArrived(complete: error == nil)
    }

    private func finishWithWhatArrived(complete: Bool) {
        lock.lock()
        let response = self.response
        let body = self.body
        lock.unlock()
        guard let response = response else { finish(.failure(OLIVAPIError.invalidReply)); return }
        finish(.success(OLIVAPIHTTPReply(response: response, data: body, complete: complete)))
    }
}

final class OLIVAPIClient: DictationProviding {
    static let engineID = "oliv-api"
    static let maxCaptureSeconds: TimeInterval = 120
    static let maxSamples = 1_920_000
    static let maxRequestBytes = 8 * 1024 * 1024
    static let maxResponseBytes = 1024 * 1024
    /// Deployed-server caps (see `cappedRemoteParams`): vocabulary and
    /// replacements are each truncated to 128 entries, every string ≤256
    /// UTF-8 bytes.
    static let maxRemoteVocabularyEntries = 128
    static let maxRemoteVocabularyBytes = 256
    static let maxRemoteReplacementPairs = 128
    static let maxRemoteReplacementBytes = 256
    private let configuration: OLIVAPIConfiguration
    private let transport: OLIVAPITransport
    private let state: OLIVAPIRequestState
    private let now: () -> Date

    init(configuration: OLIVAPIConfiguration,
         transport: OLIVAPITransport = OLIVAPIURLSessionTransport(),
         state: OLIVAPIRequestState = .shared, now: @escaping () -> Date = Date.init) {
        self.configuration = configuration
        self.transport = transport
        self.state = state
        self.now = now
    }

    func dictate(samples: [Float], options: DictationOptions) async throws -> DictationResult {
        try Task.checkCancellation()
        let data = try Self.requestBody(samples: samples, options: options)
        try state.begin(account: configuration.account, now: now())
        defer { state.end() }
        let reply = try await sendOnceMoreIfNotReached(request(path: "v1/dictate", body: data))
        let status = reply.response.statusCode
        let header = reply.response.value(forHTTPHeaderField: "Retry-After")
        if status == 429 || (status >= 500 && header != nil) {
            let now = now()
            state.postpone(account: configuration.account,
                           until: now.addingTimeInterval(Self.retryAfter(header, now: now)), now: now)
        }
        return try Self.parseReply(status: status, data: reply.data)
    }

    /// The personal dictionary on the server (server/docs/DICTIONARY.md):
    /// `ops == nil` fetches it, otherwise the operations are applied first.
    /// Independent of dictation: no busy flag, cooldown or quota involved.
    /// Throws `.unsupported` when the server predates the dictionary (404).
    func dictionary(ops: [DictionaryOp]?) async throws -> DictionarySnapshot {
        let body = try ops.map { try JSONSerialization.data(withJSONObject: ["ops": $0.map(\.wire)]) }
        let reply = try await sendOnceMoreIfNotReached(request(path: "v1/dictionary", body: body))
        if reply.response.statusCode == 404 { throw OLIVAPIError.unsupported }
        try Self.checkStatus(reply.response.statusCode)
        guard let object = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any],
              object["ok"] as? Bool == true else { throw OLIVAPIError.invalidReply }
        return try DictionarySnapshot(object)
    }

    /// A server that is there says so at once. Left alone, macOS keeps trying
    /// an address where nobody answers for 75 seconds.
    static let healthTimeout: TimeInterval = 10

    /// Liveness only; never sends a key and never gates dictation.
    func health() async throws {
        let reply = try await transport.send(request(path: "health", body: nil, authorized: false),
                                             timeout: min(configuration.timeout, Self.healthTimeout), limit: 8192)
        if Self.answeredByProxy(reply) { throw OLIVAPIError.noAnswer }
        try Self.checkStatus(reply.response.statusCode)
        struct Health: Decodable { let ok: Bool }
        guard let value = try? JSONDecoder().decode(Health.self, from: reply.data), value.ok else {
            throw OLIVAPIError.invalidReply
        }
    }

    /// Long enough to ride out a server restart, short enough to go unnoticed.
    static let resendDelay: TimeInterval = 0.5

    /// Once more, only if the first try reached no OLIV server: nothing was
    /// listening, or a proxy in front answered for a server that is away. A
    /// request the server may have worked on is never sent again.
    private func sendOnceMoreIfNotReached(_ request: URLRequest) async throws -> OLIVAPIHTTPReply {
        func send() async throws -> OLIVAPIHTTPReply {
            try await transport.send(request, timeout: configuration.timeout, limit: Self.maxResponseBytes)
        }
        do {
            let reply = try await send()
            guard Self.answeredByProxy(reply) else { return reply }
        } catch let error as OLIVAPIError where error.neverArrived {}
        do { try await Task.sleep(nanoseconds: UInt64(Self.resendDelay * 1_000_000_000)) }
        catch { throw OLIVAPIError.cancelled }
        let reply = try await send()
        if Self.answeredByProxy(reply) { throw OLIVAPIError.noAnswer }
        return reply
    }

    /// oliv-api's own errors are JSON with a `code`; the 502/530 of a proxy or
    /// tunnel whose server is away (a restart) is not. A page cut short proves
    /// nothing: the server may have worked on the request.
    static func answeredByProxy(_ reply: OLIVAPIHTTPReply) -> Bool {
        guard [502, 530].contains(reply.response.statusCode), reply.complete else { return false }
        let object = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any]
        return !(object?["code"] is String)
    }

    /// `body` makes it a JSON POST. Only `/health` goes without the key.
    private func request(path: String, body: Data?, authorized: Bool = true) -> URLRequest {
        var request = URLRequest(url: configuration.baseURL.appendingPathComponent(path))
        request.timeoutInterval = configuration.timeout
        request.setValue("oliv-macos/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                         as? String ?? "dev"), forHTTPHeaderField: "User-Agent")
        if authorized {
            request.setValue("Bearer " + configuration.apiKey, forHTTPHeaderField: "Authorization")
        }
        if let body = body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    static func requestBody(samples: [Float], options: DictationOptions) throws -> Data {
        let wav = try encodeWAV(samples)
        // The server applies the synced dictionary itself; vocabulary and
        // replacements are only filled for servers without it, truncated to
        // their caps.
        let capped = cappedRemoteParams(vocabulary: options.vocabulary,
                                         replacements: options.replacements)
        // Sorted keys give equal-length replacement ties a stable order; Mac
        // settings store a dictionary, unlike Linux's ordered TOML table.
        let data = try JSONSerialization.data(withJSONObject: [
            "wav_b64": wav.base64EncodedString(), "cleanup": options.cleanup,
            "remove_fillers": options.removeFillers, "thai_format": options.thaiFormat && options.cleanup,
            "vocabulary": capped.vocabulary, "replacements": capped.replacements,
        ], options: [.sortedKeys])
        guard data.count <= maxRequestBytes else { throw OLIVAPIError.requestTooLarge }
        return data
    }

    /// The server's caps on request `vocabulary`/`replacements` (oversized
    /// payloads are rejected with 400).
    ///
    /// Vocabulary: at most `maxRemoteVocabularyEntries` entries, each 1…
    /// `maxRemoteVocabularyBytes` UTF-8 bytes. Input order (starred-first from
    /// the derivation) is preserved, so truncation drops the least important
    /// terms first. Replacements: at most `maxRemoteReplacementPairs` pairs in
    /// sorted-key order (matching the wire order), each key/value nonempty and
    /// ≤ `maxRemoteReplacementBytes` UTF-8 bytes.
    ///
    /// Byte counts use UTF-8: Thai text runs 3 bytes/char, so a 100-char Thai
    /// word is ~300 bytes and MUST be dropped for remote. The dropped counts
    /// let the UI warn ("N dictionary terms skipped for cloud dictation").
    static func cappedRemoteParams(vocabulary: [String],
                                   replacements: [String: String])
    -> (vocabulary: [String], replacements: [String: String],
        droppedVocabulary: Int, droppedReplacements: Int) {
        var keptVocab: [String] = []
        keptVocab.reserveCapacity(min(vocabulary.count, maxRemoteVocabularyEntries))
        for term in vocabulary {
            guard keptVocab.count < maxRemoteVocabularyEntries else { break }
            let bytes = term.utf8.count
            guard bytes > 0, bytes <= maxRemoteVocabularyBytes else { continue }
            keptVocab.append(term)
        }
        var keptRepl: [String: String] = [:]
        for key in replacements.keys.sorted() {
            guard keptRepl.count < maxRemoteReplacementPairs else { break }
            guard let value = replacements[key] else { continue }
            let keyBytes = key.utf8.count
            let valueBytes = value.utf8.count
            guard keyBytes > 0, keyBytes <= maxRemoteReplacementBytes,
                  valueBytes > 0, valueBytes <= maxRemoteReplacementBytes else { continue }
            keptRepl[key] = value
        }
        return (keptVocab, keptRepl,
                vocabulary.count - keptVocab.count,
                replacements.count - keptRepl.count)
    }

    static func encodeWAV(_ samples: [Float]) throws -> Data {
        guard !samples.isEmpty else { throw OLIVAPIError.emptyAudio }
        guard samples.count <= maxSamples else { throw OLIVAPIError.audioTooLong }
        let byteCount = UInt32(samples.count * 2)
        var data = Data(capacity: 44 + Int(byteCount))
        func ascii(_ text: String) { data.append(contentsOf: text.utf8) }
        func integer<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        ascii("RIFF"); integer(byteCount + 36); ascii("WAVEfmt ")
        integer(UInt32(16)); integer(UInt16(1)); integer(UInt16(1))
        integer(UInt32(16000)); integer(UInt32(32000)); integer(UInt16(2)); integer(UInt16(16))
        ascii("data"); integer(byteCount)
        for sample in samples {
            let value = sample.isFinite ? max(-1, min(1, sample)) : 0
            integer(Int16(max(-32768, min(32767, (value * 32768).rounded()))))
        }
        return data
    }

    private static func checkStatus(_ status: Int) throws {
        if (300...399).contains(status) { throw OLIVAPIError.redirect }
        guard status == 200 else { throw OLIVAPIError.http(status) }
    }

    static func parseReply(status: Int, data: Data) throws -> DictationResult {
        try checkStatus(status)
        guard data.count <= maxResponseBytes else { throw OLIVAPIError.responseTooLarge }
        struct Reply: Decodable { let ok: Bool }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.ok,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw OLIVAPIError.invalidReply }
        let noSpeech = object["no_speech"] as? Bool ?? false
        let text = object["final"] as? String
        guard text != nil || (object["final"] == nil && noSpeech) else { throw OLIVAPIError.invalidReply }
        // The text is what counts. The rest only informs: a field that is
        // missing, or not what it should be, never costs the user their text.
        func seconds(_ key: String) -> Double {
            guard let value = object[key] as? Double, value.isFinite, value >= 0 else { return 0 }
            return value
        }
        func count(_ key: String) -> Int { max(0, object[key] as? Int ?? 0) }
        return DictationResult(raw: object["raw"] as? String ?? "", final: text ?? "",
                               tSTT: seconds("t_stt"), tCleanup: seconds("t_cleanup"),
                               llmRan: object["llm_ran"] as? Bool ?? false,
                               gateReason: object["gate_reason"] as? String ?? "",
                               guardrailFlag: object["guardrail_flag"] as? String ?? "",
                               cleanupError: object["cleanup_error"] as? String,
                               fillersRemoved: count("fillers_removed"),
                               replacementsFired: count("replacements_fired"),
                               thaiFormatFired: count("thai_format_fired"),
                               noSpeech: noSpeech,
                               sttRedecoded: object["stt_redecoded"] as? Bool ?? false,
                               engineID: engineID,
                               dictionaryRevision: object["dictionary_revision"] as? Int)
    }

    static func retryAfter(_ header: String?, now: Date) -> TimeInterval {
        guard let header = header else { return 60 }
        if !header.isEmpty, header.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt64(header) {
            return max(1, TimeInterval(n))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: header) { return max(1, date.timeIntervalSince(now)) }
        }
        return 60
    }
}
