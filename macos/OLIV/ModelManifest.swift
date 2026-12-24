import Foundation

/// `models/oliv-x1.json`, which ships in the app: the files of the OLIV X1
/// model, their sizes and their SHA-256. The server's installer reads the same.
struct ModelManifest: Decodable, Equatable {
    struct File: Decodable, Equatable {
        /// Relative: "polisher/model.safetensors".
        let path: String
        let bytes: Int64
        let sha256: String
    }

    let format: Int
    let version: String
    /// The Hugging Face repository and the commit the files are taken from.
    let repo: String
    let revision: String
    let files: [File]

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    /// Where `file` is downloaded from. `server` is another one, for tests.
    func url(of file: File, server: URL? = nil) -> URL {
        (server ?? URL(string: "https://huggingface.co")!)
            .appendingPathComponent(repo).appendingPathComponent("resolve")
            .appendingPathComponent(revision).appendingPathComponent(file.path)
    }

    static func read(_ data: Data) throws -> ModelManifest {
        let manifest = try JSONDecoder().decode(ModelManifest.self, from: data)
        let sound = manifest.format == 1 && !manifest.files.isEmpty
            && Set(manifest.files.map(\.path)).count == manifest.files.count
            && manifest.files.allSatisfy { file in
                file.bytes > 0
                    && file.sha256.count == 64 && file.sha256.allSatisfy { "0123456789abcdef".contains($0) }
                    && !file.path.split(separator: "/", omittingEmptySubsequences: false)
                        .contains { $0.isEmpty || $0.hasPrefix(".") }
            }
        guard sound else { throw CocoaError(.fileReadCorruptFile) }
        return manifest
    }

    /// The one in the app. It is part of the build, so it cannot be missing.
    static let bundled: ModelManifest = {
        do {
            guard let file = Bundle.main.url(forResource: "oliv-x1", withExtension: "json") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try read(Data(contentsOf: file))
        } catch { fatalError("oliv-x1.json in the app: \(error)") }
    }()
}
