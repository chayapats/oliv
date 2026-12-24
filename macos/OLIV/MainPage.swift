import Foundation

/// The pages of the one OLIV window.
enum MainPage: String, CaseIterable, Identifiable {
    case home, words, voice, settings
    var id: String { rawValue }
}

/// Where dictation runs.
enum DictationPlace: String, CaseIterable, Identifiable {
    case thisMac, server
    var id: String { rawValue }
}

extension OLIVSettings {
    /// "This Mac" or "a server", over the engine ids the pipeline uses.
    var place: DictationPlace {
        get { usesOLIVAPI ? .server : .thisMac }
        set { engineID = newValue == .server ? Engine.olivAPI.id : X1Profile.turboID }
    }
}
