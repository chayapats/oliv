import XCTest
@testable import OLIV

/// Every answer an OLIV server, or whatever stands in front of it, can give to
/// a dictation: over real sockets, against the client the app uses.
final class ServerContractTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suite = "oliv.server.contract.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDownWithError() throws { defaults.removePersistentDomain(forName: suite) }

    private static let key = "synthetic-key-never-real"

    private func client(_ server: MockOLIVServer, timeout: TimeInterval = 120,
                        connectTimeout: TimeInterval = 10) throws -> OLIVAPIClient {
        OLIVAPIClient(configuration: try OLIVAPIConfiguration(url: server.url, apiKey: Self.key, timeout: timeout),
                      transport: OLIVAPIURLSessionTransport(connectTimeout: connectTimeout),
                      state: OLIVAPIRequestState(defaults: defaults))
    }

    /// One second of quiet noise.
    private let samples = (0..<16_000).map { Float(($0 * 7919) % 200 - 100) / 10_000 }

    private func failure(_ server: MockOLIVServer, timeout: TimeInterval = 120,
                         file: StaticString = #filePath, line: UInt = #line) async throws -> OLIVAPIError {
        do {
            _ = try await client(server, timeout: timeout).dictate(samples: samples, options: DictationOptions(cleanup: true))
        } catch let error as OLIVAPIError {
            let text = "\(error) \(error.localizedDescription) \(error.errorDescription ?? "") \(String(reflecting: error))"
            XCTAssertFalse(text.contains(Self.key), "the key never shows in an error", file: file, line: line)
            XCTAssertFalse(text.contains("private detail"), "nor what the server wrote", file: file, line: line)
            return error
        }
        XCTFail("the dictation went through", file: file, line: line)
        return .cancelled
    }

    func testATextComesBack() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today(final: "ประชุม sprint planning"))
        let result = try await client(server).dictate(samples: samples, options: DictationOptions(cleanup: true, removeFillers: true))
        XCTAssertEqual(result.textToPaste, "ประชุม sprint planning")
        XCTAssertEqual(result.engineID, OLIVAPIClient.engineID)
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual([request.method, request.path, request.key], ["POST", "/v1/dictate", "Bearer " + Self.key])
        XCTAssertEqual(request.headers["content-type"], "application/json")
        XCTAssertEqual(request.json["cleanup"] as? Bool, true)
        let wav = try XCTUnwrap(Data(base64Encoded: request.json["wav_b64"] as? String ?? ""))
        XCTAssertEqual(wav, try OLIVAPIClient.encodeWAV(samples))
    }

    func testNoSpeechIsNotAFailure() async throws {
        let server = try MockOLIVServer { _ in .json(200, ["ok": true, "raw": "", "final": "", "no_speech": true]) }
        let result = try await client(server).dictate(samples: samples, options: DictationOptions(cleanup: true))
        XCTAssertTrue(result.noSpeech)
        XCTAssertEqual(result.textToPaste, "")
    }

    func testEveryRefusalSaysWhatItIs() async throws {
        for (status, code) in [(400, "invalid_request"), (401, "unauthorized"), (403, "forbidden"),
                               (404, "not_found"), (408, "upload_timeout"), (413, "payload_too_large"),
                               (415, "unsupported_media_type"), (429, "rate_limited"), (502, "inference_failed"),
                               (503, "unavailable"), (504, "processing_timeout")] {
            defaults.removePersistentDomain(forName: suite)
            let headers = [429, 503].contains(status) ? ["Retry-After": "60"] : [:]
            let server = try MockOLIVServer { _ in MockOLIVServer.error(status, "private detail", code, headers: headers) }
            let error = try await failure(server)
            guard case .http(status) = error else { XCTFail("\(status): \(error)"); continue }
            XCTAssertEqual(server.requests.count, 1, "\(status): the server answered, so nothing is sent again")
            if headers.isEmpty { continue }
            guard case .cooldown = try await failure(server) else { XCTFail("\(status) asks for a pause"); continue }
            XCTAssertEqual(server.requests.count, 1, "\(status): and the pause is kept")
        }
    }

    func testAProxyThatRefusesTheUploadBeforeReadingIt() async throws {
        let server = try MockOLIVServer { _ in .cut }
        server.refuseUploads = 413
        let long = [Float](repeating: 0.01, count: OLIVAPIClient.maxSamples)
        do {
            _ = try await client(server).dictate(samples: long, options: DictationOptions(cleanup: true))
            XCTFail("accepted")
        } catch OLIVAPIError.http(413) {
        } catch OLIVAPIError.network {
            // It may close the line before macOS reads the answer.
        }
    }

    /// The tunnel answers for a server that is restarting: once more, then say so.
    func testAProxyErrorIsTriedOnceMore() async throws {
        let page = "<html>502 private detail</html>"
        let away = try MockOLIVServer { _ in .page(502, page) }
        guard case .noAnswer = try await failure(away) else { return XCTFail("the server itself never said a word") }
        XCTAssertEqual(away.requests.count, 2)

        var first = true
        let back = try MockOLIVServer { request in
            defer { first = false }
            return first ? .page(502, page) : MockOLIVServer.today()(request)
        }
        let result = try await client(back).dictate(samples: samples, options: DictationOptions(cleanup: true))
        XCTAssertEqual(result.textToPaste, "สวัสดี from the server")
    }

    func testTheConnectionIsCut() async throws {
        for answer in [MockOLIVServer.Answer.cut, .cutHalfway(["ok": true, "final": String(repeating: "x", count: 400)])] {
            let server = try MockOLIVServer { _ in answer }
            guard case .network = try await failure(server) else { return XCTFail("\(answer)") }
        }
    }

    func testAnswersThatAreNotFromAnOLIVServer() async throws {
        for answer in [MockOLIVServer.Answer.page(200, "<html>private detail</html>"), .json(200, ["hello": "world"]),
                       .json(200, ["ok": true]), .json(200, ["ok": false, "error": "private detail"]), .page(200, "")] {
            let server = try MockOLIVServer { _ in answer }
            guard case .invalidReply = try await failure(server) else { return XCTFail("\(answer)") }
        }
        let endless = try MockOLIVServer { _ in .page(200, String(repeating: "x", count: OLIVAPIClient.maxResponseBytes + 1)) }
        guard case .responseTooLarge = try await failure(endless) else { return XCTFail() }
    }

    func testASlowServerIsWaitedFor() async throws {
        let server = try MockOLIVServer { .after(1.5, MockOLIVServer.today(final: "ช้าแต่มา")($0)) }
        // Nothing is given up because the answer takes longer than connecting may.
        let result = try await client(server, connectTimeout: 0.5).dictate(samples: samples, options: DictationOptions(cleanup: true))
        XCTAssertEqual(result.textToPaste, "ช้าแต่มา")
    }

    func testAServerThatNeverAnswersIsGivenUp() async throws {
        let server = try MockOLIVServer { _ in .never }
        let start = Date()
        guard case .timeout = try await failure(server, timeout: 10) else { return XCTFail() }
        XCTAssertEqual(Date().timeIntervalSince(start), 10, accuracy: 1.5)
    }

    func testAnErrorPageThatNeverEndsStillTellsItsStatus() async throws {
        let server = try MockOLIVServer { _ in .stalledError(503) }
        let start = Date()
        guard case .http(503) = try await failure(server) else { return XCTFail() }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testNothingListeningIsTriedOnceMoreAndNamed() async throws {
        let server = try MockOLIVServer(MockOLIVServer.today())
        server.close()
        let start = Date()
        guard case .refused = try await failure(server) else { return XCTFail() }
        XCTAssertGreaterThan(Date().timeIntervalSince(start), OLIVAPIClient.resendDelay)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAnUnknownNameIsNamed() async throws {
        let configuration = try OLIVAPIConfiguration(url: "https://no-such-host.invalid", apiKey: Self.key)
        let client = OLIVAPIClient(configuration: configuration, state: OLIVAPIRequestState(defaults: defaults))
        do { _ = try await client.dictate(samples: samples, options: DictationOptions(cleanup: true)); XCTFail() }
        catch OLIVAPIError.hostNotFound {
        } catch OLIVAPIError.offline {}   // the Mac running the tests has no internet
    }

    func testNoAnswerWhileConnectingIsNotTheWholeTimeout() async throws {
        // A URLProtocol that never starts stands for a host that swallows packets.
        final class Swallow: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {}
            override func stopLoading() {}
        }
        let transport = OLIVAPIURLSessionTransport(protocolClasses: [Swallow.self], connectTimeout: 0.2)
        let client = OLIVAPIClient(configuration: try OLIVAPIConfiguration(url: "http://10.0.0.1", apiKey: Self.key),
                                   transport: transport, state: OLIVAPIRequestState(defaults: defaults))
        let start = Date()
        do { _ = try await client.dictate(samples: samples, options: DictationOptions(cleanup: true)); XCTFail() }
        catch OLIVAPIError.noAnswer {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testWhatMacOSSaysBecomesWhatItMeans() {
        func meaning(_ code: Int, _ host: String = "oliv.example.com", sent: Bool = false) -> String {
            "\(OLIVAPIError.connection(code, host: host, sent: sent))"
        }
        XCTAssertEqual(meaning(NSURLErrorNotConnectedToInternet), "offline")
        XCTAssertEqual(meaning(NSURLErrorNotConnectedToInternet, "192.168.1.20"), "localNetwork",
                       "macOS reports a blocked local network as offline")
        XCTAssertEqual(meaning(NSURLErrorCannotFindHost), "hostNotFound")
        XCTAssertEqual(meaning(NSURLErrorCannotConnectToHost), "refused")
        XCTAssertEqual(meaning(NSURLErrorTimedOut), "noAnswer")
        XCTAssertEqual(meaning(NSURLErrorTimedOut, sent: true), "timeout")
        XCTAssertEqual(meaning(NSURLErrorServerCertificateHasBadDate), "certificate")
        XCTAssertEqual(meaning(NSURLErrorAppTransportSecurityRequiresSecureConnection), "insecureURL")
        XCTAssertEqual(meaning(NSURLErrorNetworkConnectionLost), "network")
    }

    /// Private addresses may use plain HTTP, and macOS must let them: the
    /// app's own rule and Info.plist's have to agree (Tailscale's range is not
    /// "local" to macOS).
    func testPlainHTTPToPrivateAddressesIsAllowedByTheAppToo() async throws {
        let security = try XCTUnwrap(Bundle.main.infoDictionary?["NSAppTransportSecurity"] as? [String: Any])
        XCTAssertEqual(security["NSAllowsLocalNetworking"] as? Bool, true)
        XCTAssertNil(security["NSAllowsArbitraryLoads"])
        XCTAssertEqual((security["NSExceptionDomains"] as? [String: Any]).map { Array($0.keys) }, ["100.64.0.0/10"])
        for host in ["10.255.255.1", "172.20.1.1", "192.168.255.254", "100.64.0.1", "100.127.255.254"] {
            XCTAssertTrue(OLIVAPIConfiguration.isPrivate(host), host)
            var request = URLRequest(url: URL(string: "http://\(host):9/health")!)
            request.httpMethod = "GET"
            do { _ = try await OLIVAPIURLSessionTransport().send(request, timeout: 0.3, limit: 10); XCTFail(host) }
            catch OLIVAPIError.insecureURL { XCTFail("macOS refuses plain HTTP to \(host)") }
            catch {}   // no such machine
        }
    }
}
