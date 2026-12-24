import CryptoKit
import Foundation

/// The files of one model on disk, and how far their download is.
///
///     oliv-x1/speech/…, polisher/…, hearing/…   the model
///     oliv-x1/receipt.json                      SHA-256 of each, once checked
///     oliv-x1/.download/<sha256>.part           bytes so far
///     oliv-x1/.download/<sha256>                whole and checked, not in place yet
///
/// Everything under `.download` is named after what it must contain, so it
/// survives a relaunch and an update of the app, whatever the file is called.
struct ModelFiles {
    let manifest: ModelManifest
    let folder: URL

    var staging: URL { folder.appendingPathComponent(".download", isDirectory: true) }
    private var receipt: URL { folder.appendingPathComponent("receipt.json") }

    func place(_ file: ModelManifest.File) -> URL { folder.appendingPathComponent(file.path) }
    func part(_ file: ModelManifest.File) -> URL { staging.appendingPathComponent(file.sha256 + ".part") }
    func checked(_ file: ModelManifest.File) -> URL { staging.appendingPathComponent(file.sha256) }

    /// Every file in place with the right size. Its contents were checked if
    /// `isReady`; if not, somebody copied the model here by hand.
    var isWhole: Bool { manifest.files.allSatisfy { ModelFolders.size(place($0)) == $0.bytes } }

    /// Names and sizes against the receipt of the last check. No hashing.
    var isReady: Bool {
        guard let data = try? Data(contentsOf: receipt),
              let checked = try? JSONDecoder().decode([String: String].self, from: data) else { return false }
        return manifest.files.allSatisfy { checked[$0.path] == $0.sha256 } && isWhole
    }

    /// Bytes of the download that are on this Mac already.
    var received: Int64 {
        manifest.files.reduce(0) { total, file in
            if [place(file), checked(file)].contains(where: { ModelFolders.size($0) == file.bytes }) {
                return total + file.bytes
            }
            return total + min(ModelFolders.size(part(file)), file.bytes)
        }
    }

    /// Write the receipt: every file in place is what the manifest says.
    func markReady() throws {
        let sums = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.path, $0.sha256) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(sums).write(to: receipt, options: .atomic)
    }

    func markChanging() throws {
        if FileManager.default.fileExists(atPath: receipt.path) { try FileManager.default.removeItem(at: receipt) }
    }
}

/// Fetches what is missing of a model, checks every file, and puts all of them
/// in place at once. Stops when its task is cancelled; whatever arrived stays,
/// and the next one goes on from there. For one `run()`.
///
/// Memory: a file is written as it arrives and hashed a megabyte at a time, so
/// a 3 GB file costs no more than a small one.
final class ModelDownload: NSObject, @unchecked Sendable {
    enum Failure: Error, Equatable {
        /// No connection, or it went and did not come back.
        case offline
        case server(Int)
        case notEnoughSpace(needed: Int64, free: Int64)
        case damaged
        case cannotWrite
    }

    enum Progress: Equatable {
        case downloading(received: Int64)
        case verifying
    }

    let files: ModelFiles
    /// Another server than huggingface.co, for tests.
    var server: URL?
    /// Seconds before each new try after a failure. A try that got something
    /// starts the list again.
    var retryDelays: [TimeInterval] = [1, 2, 5, 10]
    /// Left free on the disk: what the Mac itself needs while the model loads.
    var spaceToLeave: Int64 = 500_000_000
    var freeSpace: (URL) -> Int64? = ModelDownload.freeSpace
    /// Each one draws the download page again. At 10 MB a second this is half a
    /// point of its bar.
    var secondsBetweenReports: TimeInterval = 0.5
    /// Called on any thread, not before something arrives.
    var onProgress: (Progress) -> Void = { _ in }

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30   // without a single byte
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }()
    /// The transfer in flight. Files come one after the other.
    private let lock = NSLock()
    private var transfer: Transfer?
    private var lastReport = Date.distantPast
    private let checkOnly: Bool

    /// `checkOnly`: a file that is missing or wrong is an error, not fetched.
    init(files: ModelFiles, server: URL? = nil, checkOnly: Bool = false) {
        self.files = files
        self.server = server
        self.checkOnly = checkOnly
    }

    func run() async throws {
        defer { session.finishTasksAndInvalidate() }
        do {
            try Task.checkCancellation()
            try prepareFolder()
            var missing: [ModelManifest.File] = []
            // Small files first: a wrong address or a full disk shows at once.
            for file in files.manifest.files.sorted(by: { $0.bytes < $1.bytes }) where try !isThere(file) {
                missing.append(file)
            }
            if checkOnly, !missing.isEmpty { throw Failure.damaged }
            try checkSpace(for: missing)
            for file in missing { try await fetch(file) }
            try putInPlace()
        } catch let error where !(error is Failure || error is CancellationError) {
            throw diskFailure(error)
        }
    }

    // MARK: Before

    private func prepareFolder() throws {
        try FileManager.default.createDirectory(at: files.staging, withIntermediateDirectories: true)
        // 4 GB that can be fetched again do not belong in a backup.
        var folder = files.folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        // Leftovers of a download for another version of the model.
        let wanted = Set(files.manifest.files.flatMap { [$0.sha256, $0.sha256 + ".part"] })
        for name in try FileManager.default.contentsOfDirectory(atPath: files.staging.path) where !wanted.contains(name) {
            try? FileManager.default.removeItem(at: files.staging.appendingPathComponent(name))
        }
    }

    /// Whether `file` needs no download: checked earlier, or in place already
    /// (copied by hand, or left by a run that stopped before the receipt).
    private func isThere(_ file: ModelManifest.File) throws -> Bool {
        if ModelFolders.size(files.checked(file)) == file.bytes { return true }
        guard ModelFolders.size(files.place(file)) == file.bytes else { return false }
        onProgress(.verifying)
        return try Self.sha256(files.place(file)) == file.sha256
    }

    private func checkSpace(for missing: [ModelManifest.File]) throws {
        let needed = missing.reduce(Int64(0)) { $0 + $1.bytes - min($1.bytes, ModelFolders.size(files.part($1))) }
        guard needed > 0, let free = freeSpace(files.folder) else { return }
        if free < needed + spaceToLeave {
            throw Failure.notEnoughSpace(needed: needed + spaceToLeave, free: free)
        }
    }

    // MARK: One file

    private func fetch(_ file: ModelManifest.File) async throws {
        let isLast = file.bytes == files.manifest.files.map(\.bytes).max()
        // A file that is wrong after a clean download is wrong at its source.
        for attempt in 0..<2 {
            try await receive(file)
            if isLast { onProgress(.verifying) }
            if try Self.sha256(files.part(file)) == file.sha256 {
                try FileManager.default.moveItem(at: files.part(file), to: files.checked(file))
                return
            }
            NSLog("%@", "OLIV model: \(file.path) arrived damaged (try \(attempt + 1))")
            try FileManager.default.removeItem(at: files.part(file))
            report(force: true)
        }
        throw Failure.damaged
    }

    /// Bring the `.part` of `file` to its full size, over as many connections
    /// as that takes.
    private func receive(_ file: ModelManifest.File) async throws {
        var failures = 0
        while true {
            try Task.checkCancellation()
            let before = ModelFolders.size(files.part(file))
            if before == file.bytes { return }
            if before > file.bytes { try FileManager.default.removeItem(at: files.part(file)); continue }
            do {
                try await connect(file, from: before)
                continue
            } catch let failure as Failure {
                switch failure {
                case .offline: break
                // 416: our part did not fit the file, and is gone now.
                case let .server(code) where [408, 416, 429].contains(code) || code >= 500: break
                case .server where current?.addressExpired == true: break
                default: throw failure
                }
                if ModelFolders.size(files.part(file)) > before { failures = 0 }
                guard failures < retryDelays.count else { throw failure }
                NSLog("%@", "OLIV model: \(file.path) stopped (\(failure)); trying again")
                try await Task.sleep(nanoseconds: UInt64(retryDelays[failures] * 1_000_000_000))
                failures += 1
            }
        }
    }

    /// One request, for the bytes from `offset` on.
    private func connect(_ file: ModelManifest.File, from offset: Int64) async throws {
        let part = files.part(file)
        if offset == 0 { try Data().write(to: part) }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var request = URLRequest(url: files.manifest.url(of: file, server: server))
        // Bytes as they are in the file: a compressed answer cannot be resumed.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        let next = Transfer(file: file, handle: handle, received: offset)
        lock.withLock { transfer = next }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { next.continuation = continuation }
                // Cancelled before there was anybody to tell.
                if Task.isCancelled { finish(.failure(CancellationError())) } else { task.resume() }
            }
        } onCancel: { task.cancel() }
        try handle.synchronize()
    }

    private func finish(_ result: Result<Void, Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { transfer?.continuation = nil }
            return transfer?.continuation
        }
        waiting?.resume(with: result)
    }

    private final class Transfer {
        let file: ModelManifest.File
        let handle: FileHandle
        var received: Int64
        /// Why we stopped it ourselves.
        var failure: Error?
        /// The big files are redirected to an address that is good for a short
        /// time. Every try asks for a new one.
        var addressExpired = false
        /// Who waits for the end; nil once told.
        var continuation: CheckedContinuation<Void, Error>?

        init(file: ModelManifest.File, handle: FileHandle, received: Int64) {
            self.file = file
            self.handle = handle
            self.received = received
        }
    }

    // MARK: After

    /// All files are here and checked. Moving them is instant, and only the
    /// receipt written last makes them the model: OLIV never loads half of it.
    private func putInPlace() throws {
        try Task.checkCancellation()
        try files.markChanging()
        for file in files.manifest.files where ModelFolders.size(files.checked(file)) == file.bytes {
            let place = files.place(file)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? FileManager.default.attributesOfItem(atPath: place.path)) != nil {
                try FileManager.default.removeItem(at: place)
            }
            try FileManager.default.moveItem(at: files.checked(file), to: place)
        }
        guard files.isWhole else { throw Failure.damaged }
        try? FileManager.default.removeItem(at: files.staging)
        try files.markReady()
    }

    // MARK: Helpers

    private func report(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) >= secondsBetweenReports else { return }
        lastReport = now
        onProgress(.downloading(received: files.received))
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        let size = 1 << 20
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            try Task.checkCancellation()
            let count = read(handle.fileDescriptor, buffer.baseAddress, size)
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if count == 0 { break }
            hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What macOS says it can make free for something the user asked for, or
    /// what is free now where it has no opinion (some external disks say 0).
    static func freeSpace(at url: URL) -> Int64? {
        // A fresh URL: one that was asked before answers from its cache.
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityKey])
        let now = values?.volumeAvailableCapacity.map(Int64.init)
        return [values?.volumeAvailableCapacityForImportantUsage, now].compactMap { $0 }.max()
    }

    private func diskFailure(_ error: Error) -> Failure {
        var next: NSError? = error as NSError
        while let error = next {
            if error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileWriteOutOfSpace.rawValue
                || error.domain == NSPOSIXErrorDomain && [ENOSPC, EDQUOT].contains(Int32(error.code)) {
                return .notEnoughSpace(needed: files.manifest.totalBytes - files.received + spaceToLeave,
                                       free: freeSpace(files.folder) ?? 0)
            }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        NSLog("%@", "OLIV model: cannot write (\(error))")
        return .cannotWrite
    }
}

extension ModelDownload: URLSessionDataDelegate {
    private var current: Transfer? { lock.withLock { transfer } }

    /// The address of the file answers with another address; ask that one for
    /// the same bytes.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var request = request
        for header in ["Range", "Accept-Encoding"] {
            request.setValue(task.originalRequest?.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = current, let response = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        do {
            switch response.statusCode {
            case 206:
                let range = response.value(forHTTPHeaderField: "Content-Range") ?? ""
                guard range.hasPrefix("bytes \(transfer.received)-") else { throw Failure.damaged }
            case 200:
                // The whole file, also when we asked for the rest of it.
                try transfer.handle.truncate(atOffset: 0)
                transfer.received = 0
            case 416:
                // Our part does not fit this file: start it again.
                try transfer.handle.truncate(atOffset: 0)
                throw Failure.server(response.statusCode)
            default:
                transfer.addressExpired = [401, 403, 410].contains(response.statusCode)
                    && dataTask.currentRequest?.url != dataTask.originalRequest?.url
                throw Failure.server(response.statusCode)
            }
            let coming = response.expectedContentLength
            guard coming < 0 || transfer.received + coming == transfer.file.bytes else {
                NSLog("%@", "OLIV model: \(transfer.file.path) has \(transfer.received + coming) bytes at its source")
                throw Failure.damaged
            }
            completionHandler(.allow)
        } catch {
            transfer.failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = current, transfer.failure == nil else { return }
        do {
            guard transfer.received + Int64(data.count) <= transfer.file.bytes else { throw Failure.damaged }
            try transfer.handle.write(contentsOf: data)
            transfer.received += Int64(data.count)
            report()
        } catch {
            transfer.failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = current else { return }
        if let failure = transfer.failure {
            finish(.failure(failure))
        } else if (error as? URLError)?.code == .cancelled {
            finish(.failure(CancellationError()))
        } else if error != nil || transfer.received < transfer.file.bytes {
            finish(.failure(Failure.offline))   // the connection went, or the server hung up early
        } else {
            finish(.success(()))
        }
    }
}
