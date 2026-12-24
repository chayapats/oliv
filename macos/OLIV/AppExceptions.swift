// Apps where OLIV does something other than usual. One list for the user,
// two stored sets behind it: `verbatimApps` (typed as spoken) and
// `translationApps` (always typed in English).

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum AppException: String, CaseIterable, Identifiable {
    /// Nothing is tidied up, no voice commands, names on screen are not read.
    case asSpoken
    /// The talk key types English.
    case english

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .asSpoken: return "Type exactly what I say"
        case .english: return "Type in English"
        }
    }
}

@MainActor
struct AppExceptions {
    let settings: OLIVSettings
    let voice: VoiceEditSettings

    struct Row: Identifiable, Equatable {
        let bundleID: String
        let exception: AppException
        var id: String { bundleID }
    }

    /// An app in both sets is typed as spoken (see `VoiceEditPolicy.block`), so
    /// that is what its row says.
    var rows: [Row] {
        settings.verbatimApps.union(voice.translationApps).sorted().map {
            Row(bundleID: $0, exception: settings.verbatimApps.contains($0) ? .asSpoken : .english)
        }
    }

    func set(_ exception: AppException, for bundleID: String) {
        switch exception {
        case .asSpoken:
            settings.addVerbatimApp(bundleID)
            voice.removeTranslationApp(bundleID)
        case .english:
            voice.addTranslationApp(bundleID)
            settings.removeVerbatimApp(bundleID)
        }
    }

    func remove(_ bundleID: String) {
        settings.removeVerbatimApp(bundleID)
        voice.removeTranslationApp(bundleID)
    }
}

/// An app as people know it: its name and icon.
@MainActor
struct AppIdentity {
    let name: String
    let icon: NSImage?

    init(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            name = bundleID
            icon = nil
            return
        }
        name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        icon = NSWorkspace.shared.icon(forFile: url.path)
    }
}

struct AppExceptionsCard: View {
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var voice: VoiceEditSettings
    @State private var problem: String?
    @Environment(\.textScale) private var scale

    private var exceptions: AppExceptions { AppExceptions(settings: settings, voice: voice) }

    var body: some View {
        SettingsCard(title: "App exceptions",
                     subtitle: "Like a code editor where every word must stay as you said it, or an email app where you always write in English.") {
            let rows = exceptions.rows
            ForEach(rows) { row in
                appRow(row)
                Divider()
            }
            if rows.isEmpty {
                EmptyNote(mood: .ok, title: Text("No app needs this yet"),
                          detail: Text("OLIV works the same in every app.")) { addMenu }
            } else {
                addMenu.frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let problem { SettingsNotice(text: problem, icon: "exclamationmark.triangle", warning: true) }
        }
    }

    private func appRow(_ row: AppExceptions.Row) -> some View {
        let app = AppIdentity(bundleID: row.bundleID)
        return SettingsSides {
            HStack(spacing: 10) {
                Group {
                    if let icon = app.icon {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: "app").textSize(18).foregroundStyle(SettingsStyle.dim)
                    }
                }
                .frame(width: 26 * scale, height: 26 * scale).accessibilityHidden(true)
                Text(verbatim: app.name).textSize(13.5).lineLimit(1).truncationMode(.middle)
                    .help(Text(verbatim: row.bundleID))
            }
        } control: {
            Picker(selection: Binding(get: { row.exception }, set: { exceptions.set($0, for: row.bundleID) })) {
                ForEach(AppException.allCases) { Text($0.title).tag($0) }
            } label: { Text(verbatim: app.name) }
            .labelsHidden().pickerStyle(.menu).scaledMenu().fixedSize()
            Button("Remove") { exceptions.remove(row.bundleID) }
                .buttonStyle(.settingsText)
                .accessibilityLabel(Text("Remove \(app.name)"))
        }
    }

    /// Apps that are open now, then any app on this Mac.
    private var addMenu: some View {
        Menu {
            ForEach(openApps, id: \.bundleID) { app in
                Button { add(app.bundleID) } label: { Text(verbatim: app.name) }
            }
            Divider()
            Button("Choose another app…", action: addFromDisk)
        } label: {
            Text("Add an app").textSize(12.5, .semibold)
        }
        .menuStyle(.button).buttonStyle(.settingsText).menuIndicator(.hidden).fixedSize()
    }

    private var openApps: [(bundleID: String, name: String)] {
        let listed = Set(exceptions.rows.map(\.bundleID))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in
                guard let id = app.bundleIdentifier?.lowercased(), id != Bundle.main.bundleIdentifier?.lowercased(),
                      !listed.contains(id) else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func add(_ bundleID: String) {
        exceptions.set(.asSpoken, for: bundleID)
        problem = nil
    }

    private func addFromDisk() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add an app")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier else {
            problem = String(localized: "OLIV can’t tell this app from the others. Pick another one.")
            return
        }
        add(id)
    }
}
