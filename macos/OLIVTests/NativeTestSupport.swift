import Foundation

enum NativeTestSupport {
    static func executable() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = ProcessInfo.processInfo.environment["OLIV_TEST_WORKER"]
            ?? root.appendingPathComponent("build/native-tools/oliv-test-worker").path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw NSError(domain: "NativeTestSupport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Build native test fixtures first: bash scripts/build_dev.sh --tests-only"
            ])
        }
        return path
    }

    /// The real Rust worker from `scripts/build_native.sh`.
    static func sidecar() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("build/native-runtime/oliv-sidecar").path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw NSError(domain: "NativeTestSupport", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Build the native runtime first: bash scripts/build_native.sh"
            ])
        }
        return path
    }

    /// A made-up voice for the real worker, which asks whether somebody speaks:
    /// a throat (pulses) and a mouth (three resonances), two syllables a
    /// second. As in `rust/crates/oliv-text/tests/common/spoken.rs`.
    static func spoken(seconds: Double, loud: Float = 0.4) -> [Float] {
        let rate = 16_000.0, turn = 2 * Double.pi
        let mouth = [(pitch: 700.0, width: 110.0), (1220, 120), (2600, 160)].map { shape -> (Double, Double) in
            let hold = exp(-Double.pi * shape.width / rate)
            return (2 * hold * cos(turn * shape.pitch / rate), hold * hold)
        }
        var before = [(Double, Double)](repeating: (0, 0), count: mouth.count)
        var phase = 0.0
        let voice = (0..<Int(seconds * rate)).map { i -> Double in
            let time = Double(i) / rate
            phase += (120 + 15 * sin(turn * 1.3 * time)) / rate
            let pulse = phase >= 1 ? 1.0 : 0
            phase -= pulse
            var sum = 0.0
            for (k, shape) in mouth.enumerated() {
                let now = pulse + shape.0 * before[k].0 - shape.1 * before[k].1
                before[k] = (now, before[k].0)
                sum += now
            }
            return sum * max(0, sin(turn * 2 * time))
        }
        let peak = voice.map(abs).max() ?? 1
        return voice.map { Float($0 / peak) * loud }
    }
}
