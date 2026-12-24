// The language of OLIV's own interface: English until the user picks Thai, at
// the foot of the window's sidebar or in Settings. What people speak and what
// OLIV types has nothing to do with it.
//
// The choice is stored where macOS keeps an app's language (AppleLanguages in
// the app's own defaults), so System Settings › Language & Region shows and
// changes the same thing. macOS reads it once, at launch: OLIV opens again
// after a change.

import AppKit
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en", thai = "th"

    static let key = "AppleLanguages"
    /// The page to show after OLIV opened itself again.
    static let reopenKey = "oliv.reopenPage"

    var id: Self { self }

    /// Its own name, the same in both languages.
    var name: String { self == .thai ? "ไทย" : "English" }

    /// What the interface is in now.
    static var current: AppLanguage {
        Bundle.main.preferredLocalizations.first?.hasPrefix("th") == true ? .thai : .english
    }

    /// What macOS itself is in: System Settings has its names in this language,
    /// whatever OLIV's is. English stands for all languages OLIV does not know.
    static var ofMacOS: AppLanguage {
        let languages = CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication,
                                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        return languages?.first?.hasPrefix("th") == true ? .thai : .english
    }

    /// One text of the catalog in this language.
    func text(_ key: String) -> String {
        guard self == .thai, let path = Bundle.main.path(forResource: rawValue, ofType: "lproj") else { return key }
        return Bundle(path: path)?.localizedString(forKey: key, value: key, table: nil) ?? key
    }

    /// First thing in `main`, before anything reads a translated text.
    static func applyDefault(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        guard let domain, defaults.persistentDomain(forName: domain)?[key] == nil else { return }
        defaults.set([AppLanguage.english.rawValue], forKey: key)
    }

    func choose(reopenAt page: MainPage, defaults: UserDefaults = .standard) {
        defaults.set([rawValue], forKey: Self.key)
        Self.reopen(at: page, defaults: defaults)
    }

    static func reopen(at page: MainPage, defaults: UserDefaults = .standard) {
        defaults.set(page.rawValue, forKey: reopenKey)
    }

    /// The page OLIV was on when it opened itself again; once.
    static func pageToReopen(defaults: UserDefaults = .standard) -> MainPage? {
        defer { defaults.removeObject(forKey: reopenKey) }
        return defaults.string(forKey: reopenKey).flatMap(MainPage.init(rawValue:))
    }
}

/// The way to a page of System Settings that OLIV can't open by itself.
enum SystemPath {
    case accessibility, localNetwork, loginItems

    /// As this Mac writes it.
    func text(_ mac: AppLanguage = .ofMacOS, list: String? = SettingsNames.list(.accessibility)) -> String {
        switch self {
        case .accessibility:
            let path = mac.text("System Settings › Privacy & Security › Accessibility")
            // The way there is the same in every macOS, the name at its end is not.
            return list.map { path.replacingOccurrences(of: mac.text("Accessibility"), with: $0) } ?? path
        case .localNetwork: return mac.text("System Settings › Privacy & Security › Local Network")
        case .loginItems: return mac.text("System Settings › General › Login Items")
        }
    }
}

extension AppDelegate {
    /// Change the interface language and open OLIV again.
    func change(to language: AppLanguage, from page: MainPage) {
        guard language != .current,
              losesNothing(info: String(localized: "OLIV opens again to change the language, and keeps recordings only until then."),
                           go: String(localized: "Change the language")) else { return }
        language.choose(reopenAt: page)
        Self.openAgain()
    }

    /// Texts that are only in memory go when OLIV opens again, so ask first
    /// when something said is not text yet.
    private func losesNothing(info: String, go: String) -> Bool {
        guard !controller.kept.items.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Delete the recordings that are not text yet?")
        alert.informativeText = info
        alert.addButton(withTitle: go)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// For permissions that only an OLIV that starts now can use. By itself
    /// only when nothing is lost by it.
    func openAgainForPermissions() -> Bool {
        guard appState.status == .idle, controller.kept.items.isEmpty else { return false }
        AppLanguage.reopen(at: .home)
        Self.openAgain()
        return true
    }

    /// The button for it.
    func reopenNow() {
        guard losesNothing(info: String(localized: "OLIV opens again to use what you allowed, and keeps recordings only until then."),
                           go: String(localized: "Open OLIV again")) else { return }
        controller.kept.removeAll()
        permissions.reopenNow()
    }

    /// Wait for this OLIV to be gone, then open the same app.
    private static func openAgain() {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \"$0\" 2>/dev/null; do /bin/sleep 0.1; done; exec /usr/bin/open \"$1\"",
                            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do { try waiter.run() } catch { return NSLog("%@", "OLIV cannot open itself again: \(error)") }
        NSApp.terminate(nil)
    }
}

/// "English | ไทย", with the one in use marked.
struct LanguageSwitch: View {
    let page: MainPage
    /// For the first page OLIV ever shows, with a globe for whoever can't read it.
    var large = false
    var current = AppLanguage.current
    @EnvironmentObject private var coordinator: AppDelegate

    var body: some View {
        HStack(spacing: 8) {
            if large {
                Image(systemName: "globe").textSize(17).foregroundStyle(SettingsStyle.accent).accessibilityHidden(true)
            }
            choices
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Language")
        .help("OLIV opens again in this language. It types Thai and English either way.")
    }

    private var choices: some View {
        HStack(spacing: 2) {
            ForEach(AppLanguage.allCases) { language in
                let chosen = language == current
                Button { coordinator.change(to: language, from: page) } label: {
                    Text(verbatim: language.name)
                        .textSize(large ? 14.5 : 12, chosen ? .semibold : .regular)
                        .foregroundStyle(chosen ? SettingsStyle.accent : WindowStyle.dim)
                        .fixedSize()
                        .padding(.horizontal, large ? 16 : 10).padding(.vertical, large ? 6 : 4)
                        .background(chosen ? WindowStyle.selected : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: language.name))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(2)
        .background(WindowStyle.field, in: Capsule())
        // Two filled shapes: a stroked capsule shows a tick at each end.
        .padding(1)
        .background(large ? WindowStyle.fieldBorder : WindowStyle.line, in: Capsule())
    }
}
