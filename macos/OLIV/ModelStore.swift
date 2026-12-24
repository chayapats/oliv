import Foundation
import Network

/// The OLIV X1 model on this Mac, as every page shows it. One download of
/// several files (`models/oliv-x1.json`); the pages never see the parts.
enum ModelStoreState: Equatable {
    case missing
    case downloading(received: Int64, total: Int64)
    /// Stopped by the user, or the connection went; it goes on from here.
    case paused(received: Int64, total: Int64)
    case verifying
    case ready
    case failed(ModelStoreFailure)
}

enum ModelStoreFailure: Equatable {
    case offline
    case server(Int)
    case notEnoughSpace(needed: Int64, free: Int64)
    /// A file does not match its SHA-256 after a fresh download.
    case damaged
    case cannotWrite
}

@MainActor
final class ModelStore: ObservableObject {
    static let shared = ModelStore(folders: X1Profile.folders)

    @Published private(set) var state: ModelStoreState
    /// The large polisher is offered only on a Mac that already has its files.
    @Published private(set) var largeModelAvailable: Bool
    /// Bytes of the models of OLIV 0.2 and earlier, which X1 does not use. They
    /// stay until the user takes them off (`removeOldModels`).
    @Published private(set) var oldModelsBytes: Int64 = 0
    /// The model is here, but OLIV's own programs do not run on this Mac: what
    /// macOS said, in English, for Copy Diagnostics. Home shows
    /// `HomeState.cannotStart`. nil when they run, or were not needed yet.
    @Published var cannotStart: String?
    /// Of the running download, in whole minutes. nil until that can be told.
    @Published private(set) var minutesLeft: Int?
    /// Bytes of the whole download, from the manifest.
    let totalBytes: Int64
    private var pace = DownloadPace()

    private let disk: Disk?
    /// The download that `state` shows.
    private var download: UUID?
    /// The last one started, which may still be on its way out.
    private var task: Task<Void, Never>?
    /// The connection went and the user did not stop the download: it goes on
    /// by itself when there is a network again, or after `secondsToRetry`.
    private var retry: Task<Void, Never>?
    private lazy var network = NWPathMonitor()
    private var watchesNetwork = false
    var secondsToRetry: TimeInterval = 60

    /// Also what screenshots and tests use to show one state.
    init(state: ModelStoreState = .missing, totalBytes: Int64 = 4_003_594_557, largeModelAvailable: Bool = false,
         oldModelsBytes: Int64 = 0, cannotStart: String? = nil, minutesLeft: Int? = nil) {
        self.state = state
        self.minutesLeft = minutesLeft
        self.totalBytes = totalBytes
        self.largeModelAvailable = largeModelAvailable
        self.oldModelsBytes = oldModelsBytes
        self.cannotStart = cannotStart
        disk = nil
    }

    /// The model in `folders`. `server` is another one than huggingface.co, for
    /// tests: `OLIV_MODEL_SERVER`, or the hidden default `oliv.modelServer`.
    init(folders: ModelFolders, manifest: ModelManifest = .bundled, defaults: UserDefaults = .standard,
         oldModels: URL = ModelFolders.applicationSupport, server: URL? = ModelStore.testServer,
         configure: @escaping (ModelDownload) -> Void = { _ in }) {
        disk = Disk(folders: folders, files: ModelFiles(manifest: manifest, folder: folders.folder(.x1)),
                    defaults: defaults, oldModels: oldModels, server: server, configure: configure)
        totalBytes = manifest.totalBytes
        state = .missing
        largeModelAvailable = false
        refresh()
        oldModelsBytes = OldModels(folder: oldModels).bytes
    }

    private struct Disk {
        /// Set from the first press of Download until the model is there or the
        /// user stops it, so that a relaunch goes on.
        static let wantedKey = "oliv.modelWanted"

        let folders: ModelFolders
        let files: ModelFiles
        let defaults: UserDefaults
        let oldModels: URL
        let server: URL?
        let configure: (ModelDownload) -> Void

        /// Where a model that is being removed goes first.
        var trash: URL { files.folder.deletingLastPathComponent().appendingPathComponent(".removed-oliv-x1") }

        var wanted: Bool {
            get { defaults.bool(forKey: Self.wantedKey) }
            nonmutating set {
                if newValue { defaults.set(true, forKey: Self.wantedKey) } else { defaults.removeObject(forKey: Self.wantedKey) }
            }
        }
    }

    nonisolated static var testServer: URL? {
        (ProcessInfo.processInfo.environment["OLIV_MODEL_SERVER"] ?? UserDefaults.standard.string(forKey: "oliv.modelServer"))
            .flatMap(URL.init(string:))
    }

    var isReady: Bool { state == .ready }

    /// Look at the disk again. Cheap: names and sizes, no hashing.
    func refresh() {
        guard let disk else { return }
        let large = disk.folders.hasPolisher(.x1Pro)
        if large != largeModelAvailable { largeModelAvailable = large }
        guard download == nil else { return }
        // A developer's own folder is taken as it is.
        let ready = disk.folders.managed ? disk.files.isReady : disk.folders.hasSpeech && disk.folders.hasPolisher(.x1)
        let next: ModelStoreState
        if ready {
            next = .ready
        } else if case .failed = state {
            next = state   // until the next try
        } else {
            let received = disk.files.received
            next = received > 0 && disk.folders.managed ? .paused(received: received, total: totalBytes) : .missing
        }
        if next != state { state = next }
    }

    /// Start, or go on with what is already on disk.
    func startDownload() {
        guard let disk, download == nil, !isReady else { return }
        guard disk.folders.managed else { return state = .failed(.cannotWrite) }
        disk.wanted = true
        state = .downloading(received: disk.files.received, total: totalBytes)
        begin()
    }

    /// At launch: go on with a download that OLIV was quit in, and check a
    /// model that was copied here by hand. Nobody asked for a download then:
    /// when the check fails, it waits for the button.
    func resumeDownload() {
        guard let disk, disk.folders.managed, download == nil else { return }
        let trash = disk.trash
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: trash) }
        guard !isReady else { return }
        if disk.files.isWhole {
            state = .verifying
            begin(checkOnly: !disk.wanted)
        } else if disk.wanted {
            startDownload()
        }
    }

    func pauseDownload() {
        guard let disk else { return }
        disk.wanted = false
        stop()
        state = .missing
        refresh()
    }

    /// Take the model off this Mac.
    func removeModel() {
        guard let disk, disk.folders.managed else { return }
        disk.wanted = false
        stop()
        do {
            // Out of the way first: a download on its way out finds nothing to
            // finish, and half a model is never left under its name.
            let folder = disk.files.folder
            let trash = disk.trash
            try? FileManager.default.removeItem(at: trash)
            if FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.moveItem(at: folder, to: trash)
                try FileManager.default.removeItem(at: trash)
            }
            state = .missing
        } catch {
            NSLog("%@", "OLIV model: cannot remove it (\(error))")
            state = .failed(.cannotWrite)
        }
        refresh()
    }

    /// Take the models of OLIV 0.2 and earlier off this Mac. Only when asked:
    /// they are several GB, and an older OLIV would have to download them again.
    func removeOldModels(then next: (() -> Void)? = nil) {
        guard let disk, oldModelsBytes > 0 else { return }
        let old = OldModels(folder: disk.oldModels)
        oldModelsBytes = 0
        Task {
            oldModelsBytes = await Task.detached(priority: .userInitiated) {
                old.remove()
                return old.bytes
            }.value
            next?()
        }
    }

    /// The disk is too full, and what OLIV 0.2 left is in the way.
    func removeOldModelsAndDownload() { removeOldModels { [weak self] in self?.startDownload() } }

    // MARK: The download

    private func begin(checkOnly: Bool = false) {
        guard let disk, download == nil else { return }
        retry?.cancel()
        retry = nil
        pace = DownloadPace()
        let id = UUID()
        let work = ModelDownload(files: disk.files, server: disk.server, checkOnly: checkOnly)
        disk.configure(work)
        work.onProgress = { [weak self] progress in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(progress, of: id) } }
        }
        let previous = task
        download = id
        task = Task { [weak self] in
            await previous?.value   // two must not write the same file
            // A sleeping Mac downloads nothing. Its display may sleep.
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                              reason: "Downloading the OLIV X1 model")
            let result: Result<Void, Error>
            do { result = .success(try await work.run()) } catch { result = .failure(error) }
            ProcessInfo.processInfo.endActivity(awake)
            self?.ended(result, of: id)
        }
    }

    private func stop() {
        retry?.cancel()
        retry = nil
        if download != nil { task?.cancel() }
        download = nil
        minutesLeft = nil
    }

    private func show(_ progress: ModelDownload.Progress, of id: UUID) {
        guard download == id else { return }
        switch progress {
        case let .downloading(received):
            state = .downloading(received: received, total: totalBytes)
            pace.add(received, at: ProcessInfo.processInfo.systemUptime)
            let minutes = pace.minutesLeft(of: totalBytes)
            if minutes != minutesLeft { minutesLeft = minutes }
        case .verifying: state = .verifying
        }
    }

    private func ended(_ result: Result<Void, Error>, of id: UUID) {
        guard let disk, download == id else { return }   // stopped or replaced
        download = nil
        minutesLeft = nil
        switch result {
        case .success:
            disk.wanted = false
            state = .ready
        case let .failure(failure as ModelDownload.Failure):
            state = switch failure {
            case .offline:
                disk.files.received > 0 ? .paused(received: disk.files.received, total: totalBytes) : .failed(.offline)
            case let .server(code): .failed(.server(code))
            case let .notEnoughSpace(needed, free): .failed(.notEnoughSpace(needed: needed, free: free))
            case .damaged: .failed(.damaged)
            case .cannotWrite: .failed(.cannotWrite)
            }
            if failure == .offline { tryAgainLater() } else { disk.wanted = false }
        case .failure:
            refresh()
        }
    }

    private func tryAgainLater() {
        retry = Task { [weak self] in
            guard let seconds = self?.secondsToRetry else { return }
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self?.begin() }
        }
        guard !watchesNetwork else { return }
        watchesNetwork = true
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            MainActor.assumeIsolated {
                if let self, self.retry != nil { self.begin() }
            }
        }
        network.start(queue: .main)
    }
}

/// What OLIV 0.2 and earlier downloaded: a Hugging Face cache (`hub`, `xet`)
/// inside the folder that now holds OLIV X1.
struct OldModels {
    let folder: URL
    private var caches: [URL] { ["hub", "xet"].map { folder.appendingPathComponent($0) } }

    /// Bytes that removing them gives back. A link to a cache elsewhere on the
    /// disk counts nothing: removing it only removes the link.
    var bytes: Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        return caches.reduce(0) { total, cache in
            var total = total
            guard (try? cache.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let entries = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: Array(keys)) else { return total }
            for case let entry as URL in entries {
                guard let values = try? entry.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
            return total
        }
    }

    func remove() {
        for cache in caches where FileManager.default.fileExists(atPath: cache.path) {
            do { try FileManager.default.removeItem(at: cache) }
            catch { NSLog("%@", "OLIV model: cannot remove the old models (\(error))") }
        }
    }
}
