import Foundation
import MLX

enum WhisperWeights {
    static func load(directory: URL) throws -> [String: MLXArray] {
        let tensors = try safetensors(in: directory)
        guard !tensors.isEmpty else { throw RuntimeError.missingModel }
        var weights = [String: MLXArray]()
        for url in tensors { weights.merge(try MLX.loadArrays(url: url)) { _, new in new } }
        return weights
    }

    static func safetensors(in directory: URL) throws -> [URL] {
        // On an exFAT disk every file has a "._" companion with the same extension.
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
