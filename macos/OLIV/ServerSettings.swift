import AppKit
import SwiftUI

/// Settings: where OLIV X1 runs. This Mac, or a server the user names.
struct ServerSettingsView: View {
    @EnvironmentObject private var settings: OLIVSettings
    @StateObject private var form: ServerForm
    @ObservedObject private var link: ServerLink
    @ObservedObject private var kept: KeptRecordings
    @ObservedObject private var model: ModelStore

    /// Everything but the defaults is for screenshots.
    @MainActor init(form: ServerForm? = nil, link: ServerLink = .shared, kept: KeptRecordings = .shared,
                    model: ModelStore = .shared) {
        _form = StateObject(wrappedValue: form ?? ServerForm())
        self.link = link
        self.kept = kept
        self.model = model
    }

    var body: some View {
        SettingsCard(title: "Where OLIV X1 runs", icon: "waveform") {
            VStack(spacing: 10) {
                place(.thisMac, "This Mac", "Your voice and words stay here. Works without the internet.")
                place(.server, "A server", "Your own, or one someone shares with you. Nothing to download.")
            }
            KeptRecordingsNotice(kept: kept)
            if form.choice == .server { server }
        }
        .onAppear { form.load(settings) }
        .onChange(of: settings.place) { form.load(settings) }
        .onChange(of: form.state) { _, state in announce(state) }
    }

    private func place(_ place: DictationPlace, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        let open = form.choice == place
        return Button { form.choose(place, settings) } label: {
            HStack(spacing: 12) {
                Image(systemName: open ? "largecircle.fill.circle" : "circle").textSize(18)
                    .foregroundStyle(open ? SettingsStyle.accent : Color.secondary.opacity(0.5))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).textSize(13, .semibold)
                    Text(detail).textSize(12).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if settings.place == place, place == .thisMac || settings.serverInUse != nil {
                    SettingsBadge(text: "In use", active: true)
                }
            }
            .padding(14)
            .background(open ? SettingsStyle.accent.opacity(0.06) : Color.primary.opacity(0.015),
                        in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11)
                .strokeBorder(open ? SettingsStyle.accent.opacity(0.5) : SettingsStyle.border))
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(open ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var server: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Address").textSize(12, .medium).accessibilityHidden(true)
            OLIVTextField(label: String(localized: "Server address"), text: $form.address,
                          prompt: "https://oliv.example.com", border: SettingsStyle.border, singleLine: true,
                          onSubmit: { form.testAndUse(settings) })
        }
        VStack(alignment: .leading, spacing: 7) {
            Text("Key").textSize(12, .medium).accessibilityHidden(true)
            OLIVSecureField(label: String(localized: "Server key"), text: $form.key,
                            prompt: String(localized: "The key you were given"), border: SettingsStyle.border,
                            onSubmit: { form.testAndUse(settings) })
            Text("Kept in this Mac’s Keychain.").textSize(11).foregroundStyle(.secondary)
        }
        WrappingLine(spacing: 14, lineSpacing: 6) {
            Button { form.testAndUse(settings) } label: {
                Text(form.isInUse(settings) ? "Test again" : "Test and use this server")
            }
            .buttonStyle(.settingsPrimary)
            .disabled(form.state == .testing)
            if form.state == .testing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Testing…").textSize(12).foregroundStyle(.secondary)
                }
            }
            if settings.olivAPIConfiguration != nil {
                Button("Remove this server") { form.remove(settings) }.buttonStyle(.settingsText)
            }
        }
        result
        if let host = settings.serverInUse?.host {
            SettingsNotice(text: "What you say goes to **\(host)** and comes back as text. The words you taught OLIV are kept there too, for your other devices.",
                           icon: "arrow.up.forward.circle")
            if model.isReady {
                SettingsToggle(title: "Use this Mac when the server can’t",
                               detail: "This Mac has OLIV X1 too, so it can step in. When off, OLIV keeps your voice so you can try again.",
                               isOn: $link.thisMacHelps)
            }
        } else if settings.place == .thisMac {
            SettingsNotice(text: "Until the test works, OLIV keeps using this Mac. The test sends the key, but never your voice or your words.",
                           icon: "lock.shield")
        } else {
            SettingsNotice(text: "OLIV can’t type until the test works. The test sends the key, but never your voice or your words.",
                           icon: "lock.shield")
        }
    }

    @ViewBuilder private var result: some View {
        switch form.state {
        case .idle, .testing:
            EmptyView()
        case .failed(let problem):
            VStack(alignment: .leading, spacing: 4) {
                Label(problem.what, systemImage: "exclamationmark.triangle.fill")
                    .textSize(13, .medium).foregroundStyle(.primary)
                    .labelStyle(ResultLabel(color: .orange))
                if let next = problem.next {
                    Text(next).textSize(12).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 26)
                }
            }
            .accessibilityElement(children: .combine)
        case .passed(let report):
            VStack(alignment: .leading, spacing: 7) {
                found("\(report.host) answers")
                if report.keyChecked {
                    found("The key works")
                } else {
                    Label("This server is an older one, so OLIV couldn’t try the key. You’ll know when you first speak.",
                          systemImage: "questionmark.circle.fill")
                        .labelStyle(ResultLabel(color: .orange)).textSize(13)
                }
                found("Takes up to \(Int(report.maxSeconds / 60)) minutes at a time")
            }
        }
    }

    private func found(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .labelStyle(ResultLabel(color: SettingsStyle.accent)).textSize(13)
    }

    /// VoiceOver is on the button when the result appears below it.
    private func announce(_ state: ServerForm.State) {
        let text: String
        switch state {
        case .idle, .testing: return
        case .failed(let problem): text = [problem.what, problem.next ?? ""].joined(separator: " ")
        case .passed(let report): text = String(localized: "Connected to \(report.host)")
        }
        AccessibilityNotification.Announcement(text).post()
    }
}

private struct ResultLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.foregroundStyle(color).frame(width: 18)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}
