// The state of the OLIV X1 download in words, and the one button that goes
// with it, for the pages that show it in passing.

import SwiftUI

extension ModelStoreState {
    /// "4.0": decimal gigabytes, always rounded down: "4.0 of 4.0 GB" while
    /// bytes are still missing would be a lie.
    static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f", locale: .current, Double(bytes / 100_000_000) / 10)
    }

    /// "6.4 GB", and "350 MB" for less than one.
    static func size(_ bytes: Int64) -> String {
        bytes < 1_000_000_000 ? "\(max(1, bytes / 1_000_000)) MB" : gigabytes(bytes) + " GB"
    }

    /// What it is doing, for a row under "OLIV X1 on this Mac".
    func text(totalBytes: Int64) -> String {
        switch self {
        case .missing: return String(localized: "Not on this Mac yet")
        case .downloading(let received, let total):
            return String(localized: "Downloading: \(Self.gigabytes(received)) of \(Self.gigabytes(total)) GB")
        case .paused(let received, let total):
            return String(localized: "Stopped at \(Self.gigabytes(received)) of \(Self.gigabytes(total)) GB")
        case .verifying: return String(localized: "Checking the files…")
        case .ready: return String(localized: "Ready, uses \(Self.gigabytes(totalBytes)) GB")
        case .failed(let failure): return failure.text
        }
    }
}

extension ModelStoreFailure {
    /// What happened and what to do about it.
    var text: String {
        switch self {
        case .offline: return String(localized: "No internet. Connect and go on from where it stopped.")
        case .server(let code): return String(localized: "The download server didn’t answer (\(String(code))). Try again in a little while.")
        case .notEnoughSpace(let needed, let free):
            return String(localized: "Not enough space: it needs \(ModelStoreState.gigabytes(needed)) GB and this Mac has \(ModelStoreState.gigabytes(free)) GB free.")
        case .damaged: return String(localized: "The files didn’t arrive in one piece. Download them again.")
        case .cannotWrite: return String(localized: "OLIV couldn’t save the files on this Mac. Try again.")
        }
    }
}

extension ModelStore {
    /// The models of OLIV 0.2 may go once OLIV X1 is here to do their work, or
    /// when they take the space it needs.
    var offersOldModelRemoval: Bool {
        guard oldModelsBytes > 0 else { return false }
        if case .failed(.notEnoughSpace) = state { return true }
        return isReady
    }
}

/// Download, stop, go on: whatever comes next. Nothing when it is ready.
struct ModelNextStepButton: View {
    @ObservedObject var models: ModelStore

    var body: some View {
        switch models.state {
        case .missing:
            Button("Download (\(ModelStoreState.gigabytes(models.totalBytes)) GB)") { models.startDownload() }
                .buttonStyle(.settingsPrimary)
        case .paused: Button("Resume") { models.startDownload() }.buttonStyle(.settingsPrimary)
        case .failed: Button("Try again") { models.startDownload() }.buttonStyle(.settingsPrimary)
        case .downloading: Button("Pause") { models.pauseDownload() }.buttonStyle(.settingsText)
        case .verifying, .ready: EmptyView()
        }
    }
}
