import SwiftUI

/// Something said that is not text yet, because the server (or this Mac) could
/// not do it.
struct KeptRecording: Identifiable, Equatable {
    let id = UUID()
    let date = Date()
    let samples: [Float]
    /// Dictation or translation; a Command mode instruction is not kept, since
    /// the text it was about has moved on.
    let mode: DictationMode
    /// As resolved for the app it was spoken in.
    let cleanup: Bool
    /// Spoken while dictation ran on this Mac: it never goes to a server.
    let staysOnThisMac: Bool

    var seconds: TimeInterval { Double(samples.count) / AudioCapture.targetSampleRate }
}

/// Recordings waiting to be tried again. In memory only, never on disk: they
/// are gone when they became text, when the user deletes them, or on quitting.
@MainActor
final class KeptRecordings: ObservableObject {
    static let shared = KeptRecordings()
    /// About 77 MB. Beyond it the oldest go.
    static let maxSeconds: TimeInterval = 20 * 60

    @Published private(set) var items: [KeptRecording] = []
    /// Set by the controller that can do it.
    var onRetry: (() -> Void)?

    func keep(_ recording: KeptRecording) {
        items.append(recording)
        while items.count > 1, items.map(\.seconds).reduce(0, +) > Self.maxSeconds { items.removeFirst() }
    }

    func remove(_ ids: Set<UUID>) { items.removeAll { ids.contains($0.id) } }
    func removeAll() { items = [] }
    func retry() { onRetry?() }
}

/// For the menu: there only while something is waiting.
struct KeptRecordingsMenuItems: View {
    @ObservedObject var kept: KeptRecordings = .shared

    var body: some View {
        if !kept.items.isEmpty {
            Button("Try Again (\(kept.items.count) recordings kept)") { kept.retry() }
            Button("Delete Kept Recordings") { kept.removeAll() }
        }
    }
}

/// The same in the settings card, with what happens to them.
struct KeptRecordingsNotice: View {
    @ObservedObject var kept: KeptRecordings

    var body: some View {
        if !kept.items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SettingsNotice(text: "\(kept.items.count) recordings are not text yet. OLIV keeps them in memory until you quit, at most the last 20 minutes.",
                               icon: "waveform.badge.exclamationmark", warning: true)
                HStack(spacing: 16) {
                    Button("Try again") { kept.retry() }
                    Button("Delete them") { kept.removeAll() }
                }
                .buttonStyle(.settingsText)
            }
        }
    }
}
