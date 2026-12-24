import Foundation

/// The two sizes of the model that tidies the text. Everyone gets the small one
/// with the download; the large one is offered only where its files already are.
enum PolisherTier: String, CaseIterable, Identifiable {
    case x1 = "x1"
    case x1Pro = "x1-pro"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .x1: return "OLIV X1"
        case .x1Pro: return "OLIV X1 Large"
        }
    }

    var systemImage: String {
        switch self {
        case .x1: return "bolt.fill"
        case .x1Pro: return "sparkles"
        }
    }

    var folderName: String {
        switch self {
        case .x1: return "oliv-x1"
        case .x1Pro: return "oliv-x1-pro"
        }
    }
}

/// Where the models are on this Mac:
///
///     <root>/oliv-x1/speech/      what hears the words (both sizes use it)
///     <root>/oliv-x1/polisher/    what tidies the text
///     <root>/oliv-x1/hearing/     the ears of the model that tidies it
///     <root>/oliv-x1-pro/polisher/, <root>/oliv-x1-pro/hearing/
///
/// `root` is `~/Library/Application Support/OLIV/models`, and OLIV fills it
/// (`ModelStore`). A developer can point OLIV at models kept elsewhere, with
/// `OLIV_MODELS_DIRECTORY` or `defaults write com.oliv.app oliv.modelsDirectory
/// <path>`: the same layout, symbolic links allowed. OLIV only reads those.
struct ModelFolders: Equatable {
    static let environmentKey = "OLIV_MODELS_DIRECTORY"
    static let defaultsKey = "oliv.modelsDirectory"

    let root: URL
    /// False for a developer's own folder: nothing in it is written or deleted.
    let managed: Bool

    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OLIV/models", isDirectory: true)
    }

    static func current(environment: [String: String] = ProcessInfo.processInfo.environment,
                        defaults: UserDefaults = .standard) -> ModelFolders {
        for path in [environment[environmentKey], defaults.string(forKey: defaultsKey)] {
            if let path, !path.isEmpty {
                return ModelFolders(root: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true),
                                    managed: false)
            }
        }
        return ModelFolders(root: applicationSupport, managed: true)
    }

    func folder(_ tier: PolisherTier) -> URL { root.appendingPathComponent(tier.folderName, isDirectory: true) }
    var speech: URL { folder(.x1).appendingPathComponent("speech", isDirectory: true) }
    func polisher(_ tier: PolisherTier) -> URL { folder(tier).appendingPathComponent("polisher", isDirectory: true) }
    func hearing(_ tier: PolisherTier) -> URL { folder(tier).appendingPathComponent("hearing/audio.safetensors") }

    /// Whether the files are there that `tier` reads itself.
    func hasPolisher(_ tier: PolisherTier) -> Bool {
        let files = ["config.json", "model.safetensors", "tokenizer.json"].map { polisher(tier).appendingPathComponent($0) }
        return (files + [hearing(tier)]).allSatisfy { Self.size($0) > 0 }
    }

    var hasSpeech: Bool {
        ["config.json", "weights.safetensors"].allSatisfy { Self.size(speech.appendingPathComponent($0)) > 0 }
    }

    /// Bytes of the file at `url`, through symbolic links; 0 when there is none.
    static func size(_ url: URL) -> Int64 {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return 0 }
        return Int64(info.st_size)
    }

    /// What the worker and the model helper are told: which files to read.
    /// The ears belong to one model, so they follow it on every switch.
    func workerEnvironment(_ tier: PolisherTier) -> [String: String] {
        ["OLIV_WHISPER_MODEL_DIRECTORY": speech.resolvingSymlinksInPath().path,
         "OLIV_CLEANUP_MODEL_DIRECTORY": polisher(tier).resolvingSymlinksInPath().path,
         "OLIV_HEARING_FILE": hearing(tier).resolvingSymlinksInPath().path]
    }
}

enum X1Profile {
    /// The on-device engine. The id is the slot, whatever weights are in it: it
    /// must match the Rust worker and `ModelRuntime.speechEngine`.
    static let turboID = "oliv-typhoon-bi-v2"
    /// Fixed for the life of the process.
    static let folders = ModelFolders.current()
}
