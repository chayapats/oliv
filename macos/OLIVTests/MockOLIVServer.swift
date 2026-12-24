import Darwin
import Foundation

/// An OLIV server on this Mac's loopback for tests: real sockets, every answer
/// a server (or the thing in front of it) can give, and a record of what the
/// app sent. Synthetic sound and keys only.
final class MockOLIVServer {
    struct Request {
        let method: String
        let path: String
        /// Lowercased names.
        let headers: [String: String]
        let body: Data
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        var key: String? { headers["authorization"] }
    }

    indirect enum Answer {
        case json(Int, [String: Any], headers: [String: String] = [:])
        case page(Int, String, headers: [String: String] = [:])
        /// The connection closes without a word.
        case cut
        /// Headers and half of the body, then the connection closes.
        case cutHalfway([String: Any])
        /// The first part of an error page, then silence.
        case stalledError(Int)
        /// Nothing at all until the test is over.
        case never
        case after(TimeInterval, Answer)
    }

    let port: UInt16
    var url: String { "http://127.0.0.1:\(port)" }
    /// Answers before reading the upload, like a proxy with a size limit.
    var refuseUploads: Int?

    private let listener: Int32
    private let lock = NSLock()
    private var answer: (Request) -> Answer
    private var received: [Request] = []
    private var open: [Int32] = []
    private var closed = false

    init(_ answer: @escaping (Request) -> Answer) throws {
        self.answer = answer
        listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let socket = listener
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, size) == 0 && listen(socket, 16) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in acceptConnections() }
    }

    deinit { close() }

    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return received }
    func requests(_ path: String) -> [Request] { requests.filter { $0.path == path } }
    func setAnswer(_ answer: @escaping (Request) -> Answer) { lock.lock(); self.answer = answer; lock.unlock() }

    /// Stop listening and drop every connection: from now on "refused".
    func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(listener, SHUT_RDWR)
        Darwin.close(listener)
        open.forEach { shutdown($0, SHUT_RDWR) }
    }

    private func acceptConnections() {
        while true {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            lock.lock(); open.append(connection); lock.unlock()
            Thread.detachNewThread { [self] in
                serve(connection)
                lock.lock(); open.removeAll { $0 == connection }; lock.unlock()
                Darwin.close(connection)
            }
        }
    }

    private func serve(_ connection: Int32) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        func more() -> Bool {
            let count = read(connection, &buffer, buffer.count)
            guard count > 0 else { return false }
            data.append(contentsOf: buffer[0..<count])
            return true
        }
        let blank = Data("\r\n\r\n".utf8)
        while data.range(of: blank) == nil { guard more() else { return } }
        let end = data.range(of: blank)!
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ").map(String.init)
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { headers[parts[0].lowercased()] = parts[1] }
        }
        if let status = refuseUploads, start[0] == "POST" {
            send(.page(status, "<html>too large</html>"), to: connection)
            return
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        while data.count < end.upperBound + length { guard more() else { return } }
        let request = Request(method: start[0], path: start[1], headers: headers,
                              body: data.subdata(in: end.upperBound..<end.upperBound + length))
        lock.lock()
        received.append(request)
        let answer = self.answer
        lock.unlock()
        send(answer(request), to: connection)
    }

    private func send(_ answer: Answer, to connection: Int32) {
        func write(_ data: Data) {
            var rest = data
            while !rest.isEmpty {
                let count = rest.withUnsafeBytes { Darwin.write(connection, $0.baseAddress, $0.count) }
                guard count > 0 else { return }
                rest.removeFirst(count)
            }
        }
        func head(_ status: Int, _ type: String, _ length: Int, _ headers: [String: String]) -> Data {
            let extra = headers.map { "\($0): \($1)\r\n" }.joined()
            return Data("HTTP/1.1 \(status) Mock\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nConnection: close\r\n\(extra)\r\n".utf8)
        }
        func silence() {
            // Until the app gives up or the test closes the server.
            var byte: UInt8 = 0
            while read(connection, &byte, 1) > 0 {}
        }
        switch answer {
        case let .json(status, object, headers):
            let body = try! JSONSerialization.data(withJSONObject: object)
            write(head(status, "application/json", body.count, headers) + body)
        case let .page(status, text, headers):
            write(head(status, "text/html", text.utf8.count, headers) + Data(text.utf8))
        case .cut:
            break
        case let .cutHalfway(object):
            let body = try! JSONSerialization.data(withJSONObject: object)
            write(head(200, "application/json", body.count, [:]) + body.prefix(body.count / 2))
        case let .stalledError(status):
            write(head(status, "text/html", 5000, [:]) + Data(repeating: 0x78, count: 1000))
            silence()
        case .never:
            silence()
        case let .after(seconds, answer):
            Thread.sleep(forTimeInterval: seconds)
            send(answer, to: connection)
        }
    }

    // MARK: Today's server (API 1.0)

    static func error(_ status: Int, _ text: String, _ code: String, headers: [String: String] = [:]) -> Answer {
        .json(status, ["ok": false, "error": text, "code": code], headers: headers)
    }

    /// Answers like the API 1.0 servers people use today: `/health`, the word
    /// list and dictation, nothing else.
    static func today(final: String = "สวัสดี from the server") -> (Request) -> Answer {
        { request in
            switch (request.method, request.path) {
            case ("GET", "/health"): return .json(200, ["ok": true])
            case (_, "/v1/dictionary"):
                return .json(200, ["ok": true, "revision": 1, "max_entries": 1000, "entries": [], "rejected": []])
            case ("POST", "/v1/dictate"):
                return .json(200, ["ok": true, "raw": final, "final": final, "no_speech": false,
                                   "t_stt": 0.4, "t_cleanup": 0.1, "llm_ran": true, "dictionary_revision": 1])
            default: return error(404, "not found", "not_found")
            }
        }
    }
}
