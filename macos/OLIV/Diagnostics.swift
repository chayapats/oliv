// "Copy Diagnostics" report builder (0.1.5). A support conversation starts
// with "what version / which engine / which grants" — this puts the whole
// answer on the clipboard in one click instead of a screenshot volley.
//
// Pure over injected values so it tests hermetically. Privacy stance: people
// paste this into public issues. No key is accepted here, so no code path can
// print one; no transcript text is included, only the last dictation's timing
// and length; and paths never show the name of the account.

import Foundation

enum Diagnostics {
    static func report(
        appVersion: String, build: String, macOSVersion: String,
        engineID: String, hotkeyID: String,
        cleanupEnabled: Bool, removeFillers: Bool, formatCommands: Bool,
        thaiFormat: Bool,
        echoCancellation: Bool, duckOtherAudio: Bool,
        microphone: PermissionStatus, inputMonitoring: PermissionStatus,
        accessibility: PermissionStatus,
        model: ModelStoreState, modelFolder: String, cannotStart: String? = nil,
        lastDictation: LastDictationStats?,
        olivAPIEnabled: Bool = false,
        home: String = NSHomeDirectory()
    ) -> String {
        var lines: [String] = [
            "OLIV Diagnostics",
            "App: OLIV \(appVersion) (build \(build))",
            "macOS: \(macOSVersion)",
            "Engine: \(ResultReport.engineLabel(engineID))",
            "Hotkey: \(hotkeyID)",
            "Cleanup: \(onOff(cleanupEnabled))",
            "Remove fillers: \(onOff(removeFillers))",
            "Format commands: \(onOff(formatCommands))",
            "Thai format: \(onOff(thaiFormat))",
            // The speaker-bleed pair: without these a support report cannot tell
            // "the echo canceller is broken" from "the user turned it off".
            "Echo cancellation: \(onOff(echoCancellation))",
            "Lower other audio: \(onOff(duckOtherAudio))",
            "Permissions:",
            "- Microphone: \(label(microphone))",
            "- Input Monitoring: \(label(inputMonitoring))",
            "- Accessibility: \(label(accessibility))",
            "Model: OLIV X1, \(label(model))",
            "Model folder: \(modelFolder)",
        ]
        if let cannotStart { lines.append("OLIV X1 cannot start: \(cannotStart)") }
        if olivAPIEnabled || engineID == OLIVAPIClient.engineID {
            lines.append("OLIV API: \(onOff(olivAPIEnabled))")
        }
        lines.append("Last dictation: \(lastDictation?.summary ?? "none")")
        if let engineID = lastDictation?.engineID {
            lines.append("Last dictation engine: \(ResultReport.engineLabel(engineID))")
        }
        if let seconds = lastDictation?.microphoneStartupSeconds {
            lines.append(String(format: "Last microphone startup: %.0fms", seconds * 1000))
        }
        if let backend = lastDictation?.captureBackend {
            lines.append("Last capture backend: \(backend)")
        }
        return withoutAccountName(lines.joined(separator: "\n"), home: home)
    }

    /// `text` with the home folder written "~", and any other account's folder
    /// without its name.
    static func withoutAccountName(_ text: String, home: String) -> String {
        let end = #"(?![^/\s):,"'])"#   // "/Users/ann" is not the start of "/Users/anna"
        return text
            .replacingOccurrences(of: NSRegularExpression.escapedPattern(for: home) + end, with: "~", options: .regularExpression)
            .replacingOccurrences(of: #"/Users/(?!Shared\b)[^/\s):,"']+"#, with: "/Users/…", options: .regularExpression)
    }

    private static func onOff(_ value: Bool) -> String { value ? "on" : "off" }

    private static func label(_ model: ModelStoreState) -> String {
        func size(_ bytes: Int64) -> String { String(format: "%.2f GB", Double(bytes) / 1e9) }
        switch model {
        case .missing: return "not downloaded"
        case let .downloading(received, total): return "downloading, \(size(received)) of \(size(total))"
        case let .paused(received, total): return "download paused, \(size(received)) of \(size(total))"
        case .verifying: return "being checked"
        case .ready: return "ready"
        case .failed(.offline): return "download failed: no connection"
        case let .failed(.server(code)): return "download failed: server error \(code)"
        case let .failed(.notEnoughSpace(needed, free)):
            return "download failed: needs \(size(needed)), \(size(free)) free"
        case .failed(.damaged): return "download failed: a file does not match"
        case .failed(.cannotWrite): return "download failed: cannot write to the folder"
        }
    }

    private static func label(_ status: PermissionStatus) -> String {
        switch status {
        case .granted: return "granted"
        case .denied: return "denied"
        case .notDetermined: return "not determined"
        }
    }
}
