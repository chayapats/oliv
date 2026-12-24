// The download of the OLIV X1 model against a real HTTP server on this Mac,
// with small made-up files: resume, checks, errors, and what is left on disk.

import CryptoKit
import XCTest
@testable import OLIV

@MainActor
final class ModelStoreTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var server: RangeServer!
    private var contents: [String: Data] = [:]
    private var manifest: ModelManifest!
    private let big = "polisher/model.safetensors"
    private var free: Int64 = 1 << 40

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("oliv-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "oliv.store.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        contents = ["speech/config.json": bytes(300, seed: 1), "speech/weights.safetensors": bytes(70_000, seed: 2),
                    "polisher/config.json": bytes(500, seed: 3), big: bytes(900_000, seed: 4),
                    "polisher/tokenizer.json": bytes(9_000, seed: 5), "hearing/audio.safetensors": bytes(120_000, seed: 6)]
        manifest = ModelManifest(format: 1, version: "1", repo: "me/model", revision: "abc", files: contents.map {
            .init(path: $0.key, bytes: Int64($0.value.count), sha256: sum($0.value))
        })
        server = try RangeServer(Dictionary(uniqueKeysWithValues: contents.map { ("/me/model/resolve/abc/\($0.key)", $0.value) }))
    }

    override func tearDown() async throws {
        server.stop()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func bytes(_ count: Int, seed: UInt8) -> Data {
        var next = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15
        return Data((0..<count).map { _ in
            next ^= next << 13; next ^= next >> 7; next ^= next << 17
            return UInt8(truncatingIfNeeded: next)
        })
    }
    private func sum(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// A store as a fresh launch of the app would make it.
    private func launch(managed: Bool = true) -> ModelStore {
        let store = ModelStore(folders: ModelFolders(root: root, managed: managed), manifest: manifest, defaults: defaults,
                               oldModels: root, server: server.url) { [unowned self] download in
            let free = self.free
            download.freeSpace = { _ in free }
            download.retryDelays = [0.01, 0.01]
            download.secondsBetweenReports = 0
        }
        store.secondsToRetry = 0.05
        return store
    }
    private func path(_ name: String) -> URL { root.appendingPathComponent("oliv-x1/" + name) }
    private var part: URL { path(".download/\(sum(contents[big]!)).part") }
    private func ranges(of name: String) -> [String?] {
        server.requests.filter { $0.path.hasSuffix(name) }.map(\.range)
    }

    /// Where the requests for the rest of a file started.
    private func resumes(of name: String) -> [Int] {
        ranges(of: name).compactMap { $0.flatMap { Int($0.dropFirst("bytes=".count).dropLast()) } }
    }

    private func wait(_ store: ModelStore, _ what: String, timeout: TimeInterval = 10, line: UInt = #line,
                      until done: (ModelStoreState) -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !done(store.state) {
            guard Date() < end else { return XCTFail("never \(what): \(store.state)", line: line) }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
    private func waitReady(_ store: ModelStore, line: UInt = #line) async throws {
        try await wait(store, "ready", line: line) { $0 == .ready }
    }
    private func assertInPlace(line: UInt = #line) throws {
        for (name, data) in contents { XCTAssertEqual(try Data(contentsOf: path(name)), data, name, line: line) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path(".download").path), line: line)
    }
    private func copyModelByHand() throws {
        for (name, data) in contents {
            try FileManager.default.createDirectory(at: path(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: path(name))
        }
    }

    // MARK: Download

    func testDownloadsChecksAndPutsEverythingInPlace() async throws {
        let store = launch()
        XCTAssertEqual(store.state, .missing)
        XCTAssertEqual(store.totalBytes, manifest.totalBytes)
        var states: [ModelStoreState] = []
        let watch = store.$state.sink { states.append($0) }
        store.startDownload()
        XCTAssertEqual(store.state, .downloading(received: 0, total: manifest.totalBytes), "the press shows at once")
        try await waitReady(store)
        watch.cancel()

        try assertInPlace()
        XCTAssertEqual(server.requests.count, contents.count)
        XCTAssertTrue(server.requests.allSatisfy { $0.range == nil })
        let received = states.compactMap { state -> Int64? in
            if case let .downloading(received, _) = state { return received } else { return nil }
        }
        XCTAssertEqual(received, received.sorted(), "one progress over all files, never backwards")
        XCTAssertTrue(states.contains(.verifying))
        XCTAssertEqual(try root.appendingPathComponent("oliv-x1").resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // Nothing more to do at the next launch, and nothing is asked for.
        server.forgetRequests()
        let next = launch()
        XCTAssertEqual(next.state, .ready)
        next.resumeDownload()
        next.startDownload()
        XCTAssertEqual(next.state, .ready)
        XCTAssertEqual(server.requests, [])
    }

    func testGoesOnWhereTheConnectionWasLost() async throws {
        // Files come smallest first: five whole ones, then the big one in three parts.
        server.set(faults: [.none, .none, .none, .none, .none, .cut(after: 400_000), .cut(after: 100_000), .none])
        let store = launch()
        store.startDownload()
        try await waitReady(store)
        try assertInPlace()
        // A connection that breaks may take its last bytes with it: each next
        // request starts somewhere further on, never at the beginning.
        let starts = resumes(of: big)
        guard starts.count == 2 else { return XCTFail("\(starts.count) resumes instead of 2") }
        XCTAssertGreaterThan(starts[0], 0)
        XCTAssertGreaterThan(starts[1], starts[0])
        XCTAssertLessThanOrEqual(starts[1], 500_000)
    }

    func testGoesOnAfterARelaunch() async throws {
        server.set(faults: [.none, .none, .none, .none, .none, .stall(after: 300_000)])
        let first = launch()
        first.startDownload()
        let there = manifest.totalBytes - 900_000 + 300_000
        try await wait(first, "stalled") { $0 == .downloading(received: there, total: self.manifest.totalBytes) }
        // Quit: nothing is told to the store, its files are just there.
        let second = launch()
        XCTAssertEqual(second.state, .paused(received: there, total: manifest.totalBytes))
        second.resumeDownload()
        try await waitReady(second)
        try assertInPlace()
        XCTAssertEqual(ranges(of: big), [nil, "bytes=300000-"])
        first.pauseDownload()
    }

    func testAPausedDownloadStaysPausedUntilTheUserGoesOn() async throws {
        server.set(faults: [.none, .none, .none, .none, .none, .stall(after: 300_000)])
        let store = launch()
        store.startDownload()
        let there = manifest.totalBytes - 600_000
        try await wait(store, "stalled") { $0 == .downloading(received: there, total: self.manifest.totalBytes) }
        store.pauseDownload()
        XCTAssertEqual(store.state, .paused(received: there, total: manifest.totalBytes))
        let next = launch()
        next.resumeDownload()
        XCTAssertEqual(next.state, .paused(received: there, total: manifest.totalBytes))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ranges(of: big), [nil], "a relaunch does not go on by itself")
        next.startDownload()
        try await waitReady(next)
        try assertInPlace()
    }

    func testPauseAndGoOnAtOnceNeverWritesAFileTwice() async throws {
        let store = launch()
        for _ in 0..<20 {
            store.startDownload()
            try await Task.sleep(nanoseconds: UInt64.random(in: 0...3_000_000))
            store.pauseDownload()
        }
        store.startDownload()
        try await waitReady(store)
        // A run that was stopped after the one before it had finished leaves
        // its folder, but never anything in it.
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: path(".download").path)) ?? [], [])
        try? FileManager.default.removeItem(at: path(".download"))
        try assertInPlace()
    }

    func testAServerThatIgnoresRangeSendsTheWholeFileAgain() async throws {
        server.set(faults: [.none, .none, .none, .none, .none, .cut(after: 400_000), .ignoreRange])
        let store = launch()
        store.startDownload()
        try await waitReady(store)
        try assertInPlace()
        XCTAssertEqual(resumes(of: big).count, 1)
    }

    func testARedirectKeepsTheRange() async throws {
        let real = "/me/model/resolve/abc/\(big)"
        server.redirects = ["/me/model/resolve/moved/\(big)": real]
        manifest = ModelManifest(format: 1, version: "1", repo: "me/model", revision: "moved", files: manifest.files.filter { $0.path == big })
        server.set(faults: [.cut(after: 400_000)])
        let store = launch()
        store.startDownload()
        try await waitReady(store)
        let asked = server.requests.map(\.range)
        XCTAssertEqual(asked.count, 4)
        XCTAssertEqual(asked[0], asked[1])
        XCTAssertEqual(asked[2], asked[3])
        XCTAssertNotNil(asked[3])
        XCTAssertEqual(try Data(contentsOf: path(big)), contents[big])
    }

    func testAnExpiredAddressIsAskedForAgain() async throws {
        let first = "/me/model/resolve/moved/\(big)", signed = "/me/model/resolve/abc/\(big)"
        server.redirects = [first: signed]
        manifest = ModelManifest(format: 1, version: "1", repo: "me/model", revision: "moved", files: manifest.files.filter { $0.path == big })
        server.set(faults: [.status(403), .cut(after: 400_000), .status(403)])
        let store = launch()
        store.startDownload()
        try await waitReady(store)
        XCTAssertEqual(server.requests.map(\.path), Array(repeating: [first, signed], count: 4).flatMap { $0 })
        XCTAssertEqual(try Data(contentsOf: path(big)), contents[big])
    }

    // MARK: What can go wrong

    func testADamagedFileIsFetchedOnceMore() async throws {
        server.set(faults: [.garbage])
        let store = launch()
        store.startDownload()
        try await waitReady(store)
        try assertInPlace()
        XCTAssertEqual(server.requests.count, contents.count + 1)
    }

    func testAFileThatIsAlwaysDamagedNeverBecomesTheModel() async throws {
        server.set(faults: [.none, .none, .none, .none, .none, .garbage, .garbage])
        let store = launch()
        store.startDownload()
        try await wait(store, "failed") { $0 == .failed(.damaged) }
        for name in contents.keys { XCTAssertFalse(FileManager.default.fileExists(atPath: path(name).path), name) }
        store.refresh()
        XCTAssertEqual(store.state, .failed(.damaged), "looking again does not hide it")
        XCTAssertEqual(launch().state, .paused(received: manifest.totalBytes - 900_000, total: manifest.totalBytes))
        store.startDownload()   // "Try again" needs only that file
        server.forgetRequests()
        try await waitReady(store)
        XCTAssertEqual(server.requests.count, 1)
    }

    func testAPartThatDoesNotFitStartsAgain() async throws {
        try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 900_001).write(to: part)
        let store = launch()
        XCTAssertEqual(store.state, .paused(received: 900_000, total: manifest.totalBytes))
        store.startDownload()
        try await waitReady(store)
        try assertInPlace()
        XCTAssertEqual(ranges(of: big), [nil])
    }

    func testServerErrors() async throws {
        server.set(faults: [.status(503), .status(500)])
        let store = launch()
        store.startDownload()
        try await waitReady(store)   // a busy server is asked again

        store.removeModel()
        XCTAssertEqual(store.state, .missing)
        // The model is not there, or not public: said at once, asked once, also
        // after a relaunch, and never answered with a login.
        for code in [401, 403, 404] {
            server.forgetRequests()
            server.set(faults: [.status(code)])
            store.startDownload()
            try await wait(store, "failed") { $0 == .failed(.server(code)) }
            launch().resumeDownload()
            try await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(store.state, .failed(.server(code)))
            XCTAssertEqual(server.requests.count, 1)
            XCTAssertFalse(server.requests.contains(where: \.hasCredentials))
        }
        server.set(faults: Array(repeating: .status(503), count: 3))
        store.startDownload()
        try await wait(store, "failed") { $0 == .failed(.server(503)) }
    }

    func testNoConnection() async throws {
        server.set(faults: [.none, .cut(after: 100), .cut(after: 0), .cut(after: 0), .cut(after: 0), .cut(after: 0)])
        let store = launch()
        store.startDownload()
        try await wait(store, "paused") { if case .paused = $0 { return true } else { return false } }
        try await waitReady(store)   // and it goes on by itself
        try assertInPlace()

        store.removeModel()
        server.stop()
        store.startDownload()
        try await wait(store, "offline") { $0 == .failed(.offline) }
        store.pauseDownload()
        XCTAssertEqual(store.state, .missing)
    }

    func testNotEnoughSpace() async throws {
        free = 600_000_000
        let store = launch()
        store.startDownload()
        try await waitReady(store)   // 1.1 MB and the 500 MB to leave: enough
        store.removeModel()

        free = 501_000_000
        let small = launch()
        small.startDownload()
        let needed = manifest.totalBytes + 500_000_000
        try await wait(small, "full") { $0 == .failed(.notEnoughSpace(needed: needed, free: 501_000_000)) }
        XCTAssertEqual(FileManager.default.fileExists(atPath: part.path), false)
        // Only what is still to come has to fit.
        try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents[big]!.prefix(500_000).write(to: part)
        small.startDownload()
        try await waitReady(small)
        XCTAssertEqual(ranges(of: big).last, "bytes=500000-")
    }

    func testAFolderThatCannotBeWritten() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        let store = launch()
        store.startDownload()
        try await wait(store, "failed") { $0 == .failed(.cannotWrite) }
    }

    // MARK: What is on the disk

    func testAModelCopiedByHandIsCheckedNotDownloaded() async throws {
        try copyModelByHand()
        let store = launch()
        XCTAssertNotEqual(store.state, .ready, "nobody checked it yet")
        store.resumeDownload()
        try await waitReady(store)
        XCTAssertEqual(server.requests, [])
        try assertInPlace()
        XCTAssertEqual(launch().state, .ready)
    }

    func testOnlyAMissingOrWrongFileIsFetchedAgain() async throws {
        try copyModelByHand()
        try FileManager.default.removeItem(at: path("polisher/config.json"))
        try bytes(120_000, seed: 9).write(to: path("hearing/audio.safetensors"))   // the right size
        let store = launch()
        store.startDownload()
        try await waitReady(store)
        try assertInPlace()
        XCTAssertEqual(Set(server.requests.map(\.path)), ["/me/model/resolve/abc/polisher/config.json", "/me/model/resolve/abc/hearing/audio.safetensors"])

        try Data().write(to: path(big))
        store.refresh()
        XCTAssertNotEqual(store.state, .ready)
    }

    func testRemoveModel() async throws {
        let store = launch()
        store.startDownload()
        store.removeModel()   // also in the middle of a download
        XCTAssertEqual(store.state, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("").path))
        store.startDownload()
        try await waitReady(store)
        store.removeModel()
        XCTAssertEqual(store.state, .missing)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        let next = launch()
        next.resumeDownload()
        XCTAssertEqual(next.state, .missing, "removed stays removed")
    }

    func testADevelopersFolderIsOnlyRead() throws {
        let store = launch(managed: false)
        XCTAssertEqual(store.state, .missing)
        store.startDownload()
        XCTAssertEqual(store.state, .failed(.cannotWrite))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])

        // Other weights than the manifest's, through links.
        let elsewhere = root.appendingPathComponent("elsewhere")
        for name in ["config.json", "weights.safetensors", "model.safetensors", "tokenizer.json", "audio.safetensors"] {
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try Data([1]).write(to: elsewhere.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: path(""), withIntermediateDirectories: true)
        for name in ["speech", "polisher", "hearing"] {
            try FileManager.default.createSymbolicLink(at: path(name), withDestinationURL: elsewhere)
        }
        store.refresh()
        XCTAssertEqual(store.state, .ready)
        XCTAssertFalse(store.largeModelAvailable)
        store.removeModel()
        XCTAssertEqual(store.state, .ready)

        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("oliv-x1-pro"), withDestinationURL: path(""))
        store.refresh()
        XCTAssertTrue(store.largeModelAvailable)
    }

    func testOldModelsAreCountedAndRemovedOnlyWhenAsked() async throws {
        // A cache as OLIV 0.2.2 left it: blobs, links into them, and here a
        // repository that is a link to another disk.
        let hub = root.appendingPathComponent("hub"), kept = root.appendingPathComponent("elsewhere")
        let repo = hub.appendingPathComponent("models--a--b")
        for folder in [repo.appendingPathComponent("blobs"), repo.appendingPathComponent("snapshots/1"), kept, root.appendingPathComponent("xet/logs")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data(count: 5_000).write(to: repo.appendingPathComponent("blobs/x"))
        try FileManager.default.createSymbolicLink(atPath: repo.appendingPathComponent("snapshots/1/weights").path, withDestinationPath: "../../blobs/x")
        try Data(count: 70).write(to: root.appendingPathComponent("xet/logs/l"))
        try Data(count: 900).write(to: kept.appendingPathComponent("w"))
        try FileManager.default.createSymbolicLink(at: hub.appendingPathComponent("models--c--d"), withDestinationURL: kept)
        try copyModelByHand()

        let store = launch()
        XCTAssertEqual(store.oldModelsBytes, 5_070)
        store.resumeDownload()
        try await waitReady(store)
        XCTAssertEqual(store.oldModelsBytes, 5_070, "OLIV X1 is not one of them")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hub.path))

        store.removeOldModels()
        for _ in 0..<200 where FileManager.default.fileExists(atPath: hub.path) { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)), ["elsewhere", "oliv-x1"])
        XCTAssertEqual(try Data(contentsOf: kept.appendingPathComponent("w")).count, 900)
        XCTAssertEqual(store.oldModelsBytes, 0)
        XCTAssertEqual(launch().state, .ready)
    }

    // MARK: The manifest and the folders

    func testTheManifestInTheApp() {
        let manifest = ModelManifest.bundled
        XCTAssertEqual(manifest.files.count, 10)
        XCTAssertEqual(manifest.totalBytes, 4_003_594_557)
        XCTAssertEqual(manifest.totalBytes, ModelStore().totalBytes)
        let url = manifest.url(of: manifest.files[0]).absoluteString
        XCTAssertEqual(url, "https://huggingface.co/\(manifest.repo)/resolve/\(manifest.revision)/\(manifest.files[0].path)")
        // Everything the worker is told to read is in the download.
        let folders = ModelFolders(root: URL(fileURLWithPath: "/m"), managed: true)
        let paths = manifest.files.map { "/m/oliv-x1/" + $0.path }
        for file in [folders.speech.appendingPathComponent("weights.safetensors"), folders.polisher(.x1).appendingPathComponent("model.safetensors"),
                     folders.polisher(.x1).appendingPathComponent("tokenizer.json"), folders.hearing(.x1)] {
            XCTAssertTrue(paths.contains(file.path), file.path)
        }
    }

    func testAManifestThatPointsOutsideIsRefused() {
        func read(path: String = "a/b.json", sum: String = String(repeating: "a", count: 64), bytes: Int = 1) throws -> ModelManifest {
            let file = ["path": path, "sha256": sum, "bytes": bytes] as [String: Any]
            return try ModelManifest.read(JSONSerialization.data(withJSONObject: ["format": 1, "version": "1", "repo": "a/b", "revision": "c", "files": [file]] as [String: Any]))
        }
        XCTAssertNoThrow(try read())
        for path in ["../b", "a/../../b", "/etc/x", "a//b", ".download/x", ""] { XCTAssertThrowsError(try read(path: path), path) }
        XCTAssertThrowsError(try read(sum: "abc"))
        XCTAssertThrowsError(try read(bytes: 0))
    }

    func testWhereTheModelsAre() {
        let usual = ModelFolders.current(environment: [:], defaults: defaults)
        XCTAssertTrue(usual.managed)
        XCTAssertTrue(usual.root.path.hasSuffix("/Library/Application Support/OLIV/models"))
        defaults.set("/Volumes/Disk/models", forKey: ModelFolders.defaultsKey)
        XCTAssertEqual(ModelFolders.current(environment: [:], defaults: defaults).root.path, "/Volumes/Disk/models")
        let chosen = ModelFolders.current(environment: [ModelFolders.environmentKey: "/other"], defaults: defaults)
        XCTAssertEqual(chosen.root.path, "/other")
        XCTAssertFalse(chosen.managed)
    }
}
