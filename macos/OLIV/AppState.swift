// Shared observable app state: what the menu-bar icon, the menu and the window
// render. The transitions are driven by the hotkey, audio and sidecar layers.

import Foundation

/// One utterance's lifecycle, as surfaced to the user via the menu-bar icon.
enum DictationStatus: Equatable {
    /// Waiting for the push-to-talk key.
    case idle
    /// Key held — audio is being captured.
    case recording
    /// Key released — STT + cleanup + paste in flight.
    case processing

    var symbolName: String {
        switch self {
        case .idle: return "mic"
        case .recording: return "mic.fill"
        case .processing: return "waveform"
        }
    }

    var label: String {
        switch self {
        case .idle: return String(localized: "Idle")
        case .recording: return String(localized: "Recording…")
        case .processing: return String(localized: "Writing it down…")
        }
    }
}

/// Which engine answered, for the wrong-result report: a public GitHub issue
/// that maintainers read, so it is English on every Mac. The interface never
/// names an engine.
enum DictationExecution: Equatable {
    case onDevice, olivAPI, unknown

    init(engineID: String) {
        switch engineID {
        case X1Profile.turboID: self = .onDevice
        case OLIVAPIClient.engineID: self = .olivAPI
        default: self = .unknown
        }
    }

    var reportLabel: String {
        switch self {
        case .onDevice: return "On-device · OLIV X1"
        case .olivAPI: return "Server · OLIV API"
        case .unknown: return "Unknown engine"
        }
    }
}

/// One successful dictate's headline numbers, for the diagnostics report. Set by
/// the release worker on the provider path — the test-seam transcriber has no
/// timings.
struct LastDictationStats: Equatable {
    let chars: Int
    let sttSeconds: Double
    let cleanupSeconds: Double
    var engineID: String? = nil
    var microphoneStartupSeconds: Double? = nil
    var captureBackend: String? = nil

    /// "1.4s · 38 chars" — total time (stt + cleanup) to one decimal, for the
    /// diagnostics report (always English, like the rest of the report).
    var summary: String {
        String(format: "%.1fs · %d chars", sttSeconds + cleanupSeconds, chars)
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var status: DictationStatus = .idle
    /// Frozen at press, so settings edits cannot relabel an active utterance.
    @Published var activeEngineID: String?

    /// Master on/off for the push-to-talk listener (menu toggle). Off means
    /// the hotkey is ignored entirely; it does NOT quit the app.
    @Published var dictationEnabled: Bool = true

    /// Stats of the most recent successful dictate, or nil before the first
    /// one. Never persisted.
    @Published var lastDictation: LastDictationStats? {
        didSet { if lastDictation != nil { dictationCount += 1 } }
    }

    /// Dictations that gave text since launch, whether or not history keeps
    /// them. The first run waits for one before "Start using".
    @Published private(set) var dictationCount = 0

    /// The server did not answer the last time the window asked it.
    @Published var serverUnreachable = false

    /// A page the window should switch to; MainWindowView takes and clears it.
    @Published var requestedPage: MainPage?

    /// Recent texts for Home (0.1.5). In-memory only (see TranscriptLog);
    /// recording is gated by the history toggle at the DictationController
    /// record point, and turning the toggle off clears what's retained via
    /// `clearTranscripts()`.
    @Published private(set) var transcripts = TranscriptLog()

    func recordTranscript(_ text: String, details: TranscriptLog.Details? = nil, date: Date = Date()) {
        transcripts.add(text, details: details, date: date)
    }

    /// Home's "Fix a word": the corrected text takes the old one's place.
    func replaceTranscript(_ id: UUID, with text: String) {
        transcripts.replaceText(of: id, with: text)
    }

    func clearTranscripts() {
        // Publish-free when already empty: the coordinator calls this on EVERY
        // settings change while history is off, and a fresh TranscriptLog would
        // otherwise fire objectWillChange per keystroke in Settings.
        guard !transcripts.entries.isEmpty else { return }
        transcripts = TranscriptLog()
    }
}
