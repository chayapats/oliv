import Foundation
import Network

/// A small HTTP server on this Mac for the download tests. It serves `files`
/// by path, honours `Range`, and does what `faults` say, one per request.
final class RangeServer: @unchecked Sendable {
    enum Fault {
        case none
        case status(Int)
        /// Close the connection after this many bytes of the body.
        case cut(after: Int)
        /// Send this many bytes of the body, then nothing.
        case stall(after: Int)
        case ignoreRange
        /// Answer with other bytes of the same length.
        case garbage
    }
    struct Request: Equatable { let path: String; let range: String?; var hasCredentials = false }

    private let queue = DispatchQueue(label: "range-server")
    private let listener: NWListener
    private var connections: [NWConnection] = []
    private var files: [String: Data]
    private var faults: [Fault] = []
    private var seen: [Request] = []
    /// Paths answered with a redirect to another.
    var redirects: [String: String] = [:]

    var requests: [Request] { queue.sync { seen } }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }

    init(_ files: [String: Data]) throws {
        self.files = files
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw POSIXError(.ETIMEDOUT) }
    }

    deinit { listener.cancel() }

    func set(faults: [Fault]) { queue.sync { self.faults = faults } }
    func forgetRequests() { queue.sync { seen = [] } }
    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
        }
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ head: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, error in
            guard let self, let data, error == nil else { return }
            let head = head + data
            if head.suffix(4) == Data("\r\n\r\n".utf8) { self.answer(connection, String(decoding: head, as: UTF8.self)) }
            else { self.read(connection, head) }
        }
    }

    private func answer(_ connection: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let path = String(lines[0].split(separator: " ")[1])
        let range = lines.first { $0.lowercased().hasPrefix("range:") }?.dropFirst(6).trimmingCharacters(in: .whitespaces)
        let credentials = lines.contains { $0.lowercased().hasPrefix("authorization:") || $0.lowercased().hasPrefix("cookie:") }
        seen.append(Request(path: path, range: range, hasCredentials: credentials))
        if let target = redirects[path] {
            return send(connection, "302 Found", ["Location": target], Data(), close: true)
        }
        let fault = faults.isEmpty ? Fault.none : faults.removeFirst()
        if case let .status(code) = fault { return send(connection, "\(code) No", [:], Data("no".utf8), close: true) }
        guard var body = files[path] else { return send(connection, "404 Not Found", [:], Data(), close: true) }
        if case .garbage = fault { body = Data(repeating: 0x2a, count: body.count) }
        var status = "200 OK"
        var headers = ["Content-Length": "\(body.count)"]
        if let range, let start = Int(range.dropFirst("bytes=".count).dropLast()) {
            if case .ignoreRange = fault {} else if start >= body.count {
                return send(connection, "416 Range Not Satisfiable", [:], Data(), close: true)
            } else {
                headers["Content-Range"] = "bytes \(start)-\(body.count - 1)/\(body.count)"
                body = body.dropFirst(start)
                headers["Content-Length"] = "\(body.count)"
                status = "206 Partial Content"
            }
        }
        switch fault {
        case let .cut(after):
            send(connection, status, headers, body.prefix(after), close: false)
            // Closed at once, a busy Mac can lose these bytes with the
            // connection: nothing to go on from, and no range to ask for.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
            }
        case let .stall(after): send(connection, status, headers, body.prefix(after), close: false)
        default: send(connection, status, headers, body, close: true)
        }
    }

    private func send(_ connection: NWConnection, _ status: String, _ headers: [String: String], _ body: Data, close: Bool) {
        var head = "HTTP/1.1 \(status)\r\nConnection: close\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        if headers["Content-Length"] == nil { head += "Content-Length: \(body.count)\r\n" }
        connection.send(content: Data((head + "\r\n").utf8) + body, contentContext: close ? .finalMessage : .defaultMessage,
                        isComplete: close, completion: .contentProcessed { _ in })
    }
}
