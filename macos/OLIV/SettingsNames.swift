// What System Settings calls its lists on this Mac. The names change between
// versions of macOS ("Accessibility" is "Device Control and Data Access" in
// macOS 27), and somebody who looks for the old one finds nothing. So OLIV reads
// them where System Settings keeps them, in the language macOS is in.

import Foundation

enum SettingsNames {
    static let table = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/Resources/Localizable.loctable")

    private static let keys: [PermissionKind: String] = [
        .microphone: "MICROPHONE", .accessibility: "ACCESSIBILITY", .inputMonitoring: "LISTEN_EVENT",
    ]
    private static let thisMac = read(table, preferring: macLanguages)

    /// nil: this macOS keeps its names elsewhere, and OLIV's own have to do.
    static func list(_ kind: PermissionKind) -> String? { keys[kind].flatMap { thisMac[$0] } }

    /// On the button macOS offers after Input Monitoring is switched on.
    static var quitAndReopen: String { thisMac["QUIT_APP"] ?? AppLanguage.ofMacOS.text("Quit & Reopen") }

    private static var macLanguages: [String] {
        CFPreferencesCopyValue(AppLanguage.key as CFString, kCFPreferencesAnyApplication,
                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
    }

    /// The texts of one language: the file holds one table for each.
    static func read(_ file: URL, preferring languages: [String]) -> [String: String] {
        guard let data = try? Data(contentsOf: file),
              let tables = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        let all = tables.filter { $0.value is [String: Any] && $0.key != "LocProvenance" }
        guard let language = Bundle.preferredLocalizations(from: Array(all.keys), forPreferences: languages).first,
              let table = all[language] as? [String: Any] else { return [:] }
        return table.compactMapValues { $0 as? String }.filter { !$0.value.isEmpty }
    }
}
