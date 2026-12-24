// "My words": one field that adds a word or a correction, above one list.
// The rules live in `WordDraft` and `RemovedWords`, which know nothing of
// SwiftUI; the store is `OLIVSettings` and its Dictionary functions.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What is being typed: a word to spell right, or a correction.
struct WordDraft: Equatable {
    var word = ""
    /// What OLIV hears instead of `word`.
    var heard = ""
    /// Two fields are open. With one field, "heard -> word" does the same.
    var isCorrection = false

    init(word: String = "", heard: String = "", isCorrection: Bool = false) {
        self.word = word
        self.heard = heard
        self.isCorrection = isCorrection
    }

    init(_ entry: DictionaryEntry) {
        let heard = entry.correction ?? ""
        self.init(word: entry.word, heard: heard, isCorrection: !heard.isEmpty)
    }

    enum Problem: Equatable {
        /// Something is still missing; not worth a message.
        case incomplete
        case noLetters
        case tooLong
        case alreadyThere
    }

    private static let arrows = ["->", "→", "=>"]

    /// The pair as it would be saved.
    var pair: (word: String, heard: String?) {
        if isCorrection { return (DictionaryEntry.trimmed(word), DictionaryEntry.trimmed(heard)) }
        for arrow in Self.arrows {
            guard let range = word.range(of: arrow) else { continue }
            return (DictionaryEntry.trimmed(String(word[range.upperBound...])),
                    DictionaryEntry.trimmed(String(word[..<range.lowerBound])))
        }
        return (DictionaryEntry.trimmed(word), nil)
    }

    /// Written in one field with an arrow: the page shows how it was understood.
    var isTypedCorrection: Bool { !isCorrection && !(pair.heard ?? "").isEmpty && !pair.word.isEmpty }

    /// Why this can't be saved, or nil. `editing` is the entry being changed.
    func problem(in entries: [DictionaryEntry], editing: String? = nil) -> Problem? {
        let (word, heard) = pair
        if word.isEmpty || heard?.isEmpty == true { return .incomplete }
        let fields = [word, heard].compactMap { $0 }
        if fields.contains(where: { DictionaryEntry.fieldLength($0) > DictionaryEntry.maxFieldLength }) { return .tooLong }
        if !fields.allSatisfy(DictionaryEntry.hasWordContent) { return .noLetters }
        let key = DictionaryEntry(word: word, correction: heard).dedupeKey()
        return entries.contains { $0.id != editing && $0.dedupeKey() == key } ? .alreadyThere : nil
    }

    var isLong: Bool { DictionaryEntry(word: pair.word, correction: pair.heard).needsLengthWarning }

    /// The word that `heard` is already corrected to, if another one is.
    func otherWord(in entries: [DictionaryEntry], editing: String? = nil) -> String? {
        guard let heard = pair.heard, !heard.isEmpty else { return nil }
        let mine = DictionaryEntry.dedupeKey(for: pair.word), key = DictionaryEntry.dedupeKey(for: heard)
        return entries.first {
            $0.id != editing && $0.correction.map(DictionaryEntry.dedupeKey(for:)) == key
                && DictionaryEntry.dedupeKey(for: $0.word) != mine
        }?.word
    }
}

/// Words just deleted, and how they come back: to their place, with their
/// star, switch and id, unless the same word has been added since.
struct RemovedWords: Equatable {
    struct Item: Equatable {
        let offset: Int
        let entry: DictionaryEntry
    }
    let items: [Item]

    init(_ ids: Set<String>, from entries: [DictionaryEntry]) {
        items = entries.enumerated().filter { ids.contains($0.element.id) }.map { Item(offset: $0.offset, entry: $0.element) }
    }

    func restored(to entries: [DictionaryEntry]) -> [DictionaryEntry] {
        var out = entries
        for item in items {
            let key = item.entry.dedupeKey()
            guard !out.contains(where: { $0.id == item.entry.id || $0.dedupeKey() == key }) else { continue }
            out.insert(item.entry, at: min(item.offset, out.count))
        }
        return out
    }
}

/// A saved CSV payload for the export sheet.
struct DictionaryCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String

    init(text: String = "") { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct WordsPage: View {
    @EnvironmentObject private var coordinator: AppDelegate

    var body: some View { WordsPageContent(sync: coordinator.dictionarySync) }
}

struct WordsPageContent: View {
    @ObservedObject var sync: DictionarySync
    @EnvironmentObject private var settings: OLIVSettings
    @EnvironmentObject private var appState: AppState
    @Environment(\.undoManager) private var undoManager
    @Environment(\.tightPage) private var tight
    @Environment(\.textScale) private var scale

    @State private var draft: WordDraft
    @State private var search: String
    @State private var editingID: String?
    @State private var edit = WordDraft()
    @State private var selection: Set<String>?
    @State private var removed: Removed?
    @State private var message: Message?
    @State private var showImporter = false
    @State private var showExporter = false
    @State private var exportDocument = DictionaryCSVDocument()
    /// Where the cursor is, among the fields of this page.
    @State private var focus: Field?

    private enum Field: Hashable { case heard, word, search, editHeard, editWord }

    /// The last thing deleted, for the bar that brings it back.
    enum Removed: Equatable {
        case words(RemovedWords)
        case snippet(spoken: String, text: String)
    }

    struct Message: Equatable {
        let text: String
        var warning = false
    }

    /// The states other than the first one are for screenshots.
    init(sync: DictionarySync, draft: WordDraft = WordDraft(), search: String = "", editing: DictionaryEntry? = nil,
         selection: Set<String>? = nil, removed: Removed? = nil, message: Message? = nil) {
        self.sync = sync
        _draft = State(initialValue: draft)
        _search = State(initialValue: search)
        _editingID = State(initialValue: editing?.id)
        _edit = State(initialValue: editing.map(WordDraft.init) ?? WordDraft())
        _selection = State(initialValue: selection)
        _removed = State(initialValue: removed)
        _message = State(initialValue: message)
    }

    /// The newest word first: it is the one people look for after adding it.
    private var shown: [DictionaryEntry] { settings.dictionarySearch(search).reversed() }

    var body: some View {
        SettingsPane {
            SettingsPageHeader(title: "My words",
                               subtitle: "Names and words OLIV should spell your way", mascot: .love) { moreMenu }
            if let message {
                HStack(spacing: 10) {
                    SettingsNotice(text: message.text, icon: message.warning ? "exclamationmark.triangle" : "checkmark.circle",
                                   warning: message.warning)
                    Button("OK") { self.message = nil }.buttonStyle(.settingsText)
                }
            }
            syncProblems
            if !settings.autoLearnCandidates.isEmpty { suggestions }
            addBox
            wordList
            if !settings.legacySnippets.isEmpty { olderReplacements }
            learnBox
        }
        .overlay(alignment: .bottom) { undoBar }
        .background {
            Button("Search") { focus = .search }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        .onAppear { sync.refresh() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.commaSeparatedText],
                      allowsMultipleSelection: false, onCompletion: importCSV)
        .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .commaSeparatedText,
                      defaultFilename: "oliv-dictionary.csv") { result in
            if case let .failure(error) = result {
                message = Message(text: String(localized: "Export failed: \(error.localizedDescription)"), warning: true)
            }
        }
    }

    // MARK: Menu and sync

    private var moreMenu: some View {
        Menu {
            Button("Import from a CSV file…") { showImporter = true }
            Button("Export as a CSV file…") {
                exportDocument = DictionaryCSVDocument(text: settings.exportDictionaryCSV())
                showExporter = true
            }
            .disabled(settings.dictionaryEntries.isEmpty)
            Divider()
            Button("Select several words") { cancelEdit(); selection = [] }
                .disabled(settings.dictionaryEntries.isEmpty)
            if let syncLine {
                Divider()
                Text(verbatim: syncLine)
                Button("Sync now") { sync.refresh() }
            }
        } label: {
            Image(systemName: "ellipsis.circle").textSize(16)
        }
        .menuStyle(.button).buttonStyle(.settingsText).menuIndicator(.hidden).fixedSize()
        .help("Import, export and more")
        .accessibilityLabel("Import, export and more")
    }

    /// nil when no server shares this list: nothing to say about it.
    private var syncLine: String? {
        switch sync.status {
        case .localOnly: return nil
        case .syncing: return String(localized: "Sending to your server…")
        case .synced: return String(localized: "Your server has the same words")
        case .waiting: return String(localized: "Saved here. Goes to your server when it answers.")
        case .unsupported: return String(localized: "Your server doesn’t keep words. They still work here.")
        case .failed: return String(localized: "Couldn’t send to your server")
        }
    }

    @ViewBuilder
    private var syncProblems: some View {
        if case .failed(let reason) = sync.status {
            SettingsNotice(text: "Your words are saved here but not on your server: \(reason)",
                           icon: "exclamationmark.triangle", warning: true)
        }
        if sync.status != .localOnly, !sync.rejectedWords.isEmpty {
            SettingsNotice(text: "Your server didn’t take these words, because it has them already or is full: \(sync.rejectedWords.joined(separator: ", "))",
                           icon: "exclamationmark.triangle", warning: true)
        }
    }

    // MARK: Suggestions

    private var suggestions: some View {
        SettingsCard(title: "Add these words?", icon: "sparkles",
                     subtitle: "OLIV spotted these. It only adds the ones you pick.", highlighted: true) {
            ForEach(settings.autoLearnCandidates) { candidate in
                if candidate.id != settings.autoLearnCandidates.first?.id { Divider() }
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        WordPair(word: candidate.word, heard: candidate.correction)
                        Text(candidate.reason == AutoLearnCandidate.reasonUndoRedictate
                             ? "You took this back and said it again"
                             : "A recent text has a word much like the one you added")
                            .textSize(12.5).foregroundStyle(SettingsStyle.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("No") { settings.dismissCandidate(candidate.id) }
                        .buttonStyle(.settingsText)
                        .accessibilityLabel("Don’t add \(candidate.word)")
                    Button("Add") { settings.approveCandidate(candidate.id) }
                        .buttonStyle(.settingsPrimary)
                        .accessibilityLabel("Add \(candidate.word)")
                }
            }
            if settings.autoLearnCandidates.count > 1 {
                Divider()
                Button("No to all") { settings.clearCandidates() }.buttonStyle(.settingsText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    // MARK: Adding

    private var addBox: some View {
        let problem = draft.problem(in: settings.dictionaryEntries)
        return SettingsBox(highlighted: true) {
            if draft.isCorrection {
                sideBySide {
                    labelled("When OLIV hears") {
                        WordField("e.g. กราฟาน่า", text: $draft.heard, label: "When OLIV hears",
                                  focus: $focus.isFocused(.heard), submit: add)
                    }
                    arrow
                    labelled("Type this") {
                        WordField("e.g. Grafana", text: $draft.word, label: "Type this",
                                  focus: $focus.isFocused(.word), submit: add)
                    }
                    Button("Add", action: add).buttonStyle(.settingsPrimary).disabled(problem != nil).padding(.bottom, 2)
                }
                Button("Just add a word") {
                    draft = WordDraft(word: draft.word)
                    focus = .word
                }
                .buttonStyle(.settingsText)
            } else {
                HStack(spacing: 10) {
                    WordField("Type a word or a name, like Grafana", text: $draft.word,
                              label: "New word", focus: $focus.isFocused(.word), submit: add)
                    Button("Add", action: add).buttonStyle(.settingsPrimary).disabled(problem != nil)
                }
                Button("Does OLIV hear something else? Tell it what") {
                    let (word, heard) = draft.pair
                    draft = WordDraft(word: word, heard: heard ?? "", isCorrection: true)
                    focus = .heard
                }
                .buttonStyle(.settingsText(wraps: true))
            }
            if draft.isTypedCorrection {
                Text("When OLIV hears “\(draft.pair.heard ?? "")”, it types “\(draft.pair.word)”.")
                    .textSize(12.5).foregroundStyle(SettingsStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DraftNote(problem: problem, isLong: draft.isLong,
                      otherWord: draft.otherWord(in: settings.dictionaryEntries))
        }
    }

    /// Fields in a row, or below each other when the text is large.
    private func sideBySide<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let layout = tight ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                           : AnyLayout(HStackLayout(alignment: .bottom, spacing: 10))
        return layout(content)
    }

    @ViewBuilder
    private var arrow: some View {
        if !tight {
            Image(systemName: "arrow.right").foregroundStyle(SettingsStyle.dim).padding(.bottom, 9 * scale)
                .accessibilityHidden(true)
        }
    }

    private func labelled<Content: View>(_ label: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).textSize(12.5, .medium).foregroundStyle(SettingsStyle.dim)
            content()
        }
    }

    private func add() {
        guard draft.problem(in: settings.dictionaryEntries) == nil else { return }
        let (word, heard) = draft.pair
        settings.addDictionaryEntry(word: word, correction: heard)
        if heard == nil { suggestCorrection(for: word) }
        search = ""
        draft = WordDraft(isCorrection: draft.isCorrection)
        focus = draft.isCorrection ? .heard : .word
    }

    /// The word was just added by hand: if a recent text shows what OLIV heard
    /// instead, that correction joins the suggestions. The user asked, so this
    /// works with suggestions from undo switched off.
    private func suggestCorrection(for word: String) {
        let recent = appState.transcripts.entries.map(\.text)
        guard let candidate = AutoLearn.proposeCorrectionForNewWord(word: word, recentTexts: recent),
              candidate.correction != nil else { return }
        settings.proposeAutoLearnCandidates([candidate], explicit: true)
    }

    // MARK: The list

    private var wordList: some View {
        VStack(alignment: .leading, spacing: 8) {
            let layout = tight ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                               : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Text("All words · \(settings.dictionaryEntries.count)").textSize(13.5, .semibold)
                    .accessibilityAddTraits(.isHeader)
                if !tight { Spacer(minLength: 0) }
                if selection != nil {
                    selectionBar
                } else if !settings.dictionaryEntries.isEmpty {
                    searchField
                }
            }
            .padding(.leading, 2).frame(minHeight: 28)
            SettingsBox {
                if shown.isEmpty {
                    emptyList
                } else {
                    LazyVStack(alignment: .leading, spacing: 11) {
                        ForEach(shown) { entry in
                            if entry.id != shown.first?.id { Divider() }
                            if editingID == entry.id { editRow(entry) } else { wordRow(entry) }
                        }
                    }
                }
            }
        }
    }

    private var searchField: some View {
        OLIVTextField(label: String(localized: "Search"), text: $search, prompt: String(localized: "Search"),
                      border: SettingsStyle.border, icon: "magnifyingglass", fontSize: 13, singleLine: true,
                      clearButton: true, focus: $focus.isFocused(.search), onCancel: { search = "" })
            .frame(maxWidth: tight ? .infinity : 210 * scale)
    }

    private var selectionBar: some View {
        HStack(spacing: 14) {
            Button("Select all") { selection = Set(shown.map(\.id)) }.buttonStyle(.settingsText)
            Button("Delete \(selection?.count ?? 0) words") {
                remove(selection ?? [])
                selection = nil
            }
            .buttonStyle(.settingsText).disabled(selection?.isEmpty != false)
            Button("Done") { selection = nil }.buttonStyle(.settingsText)
        }
    }

    @ViewBuilder
    private var emptyList: some View {
        if settings.dictionaryEntries.isEmpty {
            EmptyNote(mood: .ok, title: Text("No words yet"),
                      detail: Text("Start with your name, your team, or a word you often have to fix."))
        } else {
            EmptyNote(mood: .shock, title: Text("“\(search)” isn’t here yet")) {
                Button("Add it") {
                    draft = WordDraft(word: search)
                    search = ""
                    focus = .word
                }
                .buttonStyle(.settingsText)
            }
        }
    }

    private func wordRow(_ entry: DictionaryEntry) -> some View {
        HStack(spacing: 10) {
            if selection != nil {
                Toggle("Select \(entry.word)", isOn: Binding(
                    get: { selection?.contains(entry.id) == true },
                    set: { if $0 { selection?.insert(entry.id) } else { selection?.remove(entry.id) } }))
                    .toggleStyle(.checkbox).labelsHidden()
            } else {
                Button { settings.setDictionaryEntryStarred(id: entry.id, starred: !entry.starred) } label: {
                    Image(systemName: entry.starred ? "star.fill" : "star").textSize(13)
                        .foregroundStyle(entry.starred ? SettingsStyle.accent : SettingsStyle.dim.opacity(0.7))
                        .frame(width: 20 * scale, height: 22 * scale).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(entry.starred ? "Important word" : "Mark as important, so OLIV listens for it first")
                .accessibilityLabel(entry.starred ? "\(entry.word) is important" : "Mark \(entry.word) as important")
            }
            WordPair(word: entry.word, heard: entry.correction).opacity(entry.enabled ? 1 : 0.5)
            Spacer(minLength: 8)
            if selection == nil {
                Button("Edit") {
                    edit = WordDraft(entry)
                    editingID = entry.id
                    focus = .editWord
                }
                .buttonStyle(.settingsText).accessibilityLabel("Edit \(entry.word)")
                Button("Delete") { remove([entry.id]) }
                    .buttonStyle(.settingsText).accessibilityLabel("Delete \(entry.word)")
                Toggle("Use \(entry.word)", isOn: Binding(
                    get: { entry.enabled },
                    set: { settings.setDictionaryEntryEnabled(id: entry.id, enabled: $0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .help(entry.enabled ? "On" : "Off")
            }
        }
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.word, forType: .string)
            }
        }
    }

    private func editRow(_ entry: DictionaryEntry) -> some View {
        let problem = edit.problem(in: settings.dictionaryEntries, editing: entry.id)
        return VStack(alignment: .leading, spacing: 9) {
            sideBySide {
                labelled("When OLIV hears") {
                    WordField("Leave empty if it hears it right", text: $edit.heard, label: "When OLIV hears",
                              focus: $focus.isFocused(.editHeard), submit: save, cancel: cancelEdit)
                }
                arrow
                labelled("Type this") {
                    WordField("Word", text: $edit.word, label: "Type this",
                              focus: $focus.isFocused(.editWord), submit: save, cancel: cancelEdit)
                }
            }
            DraftNote(problem: problem, isLong: edit.isLong,
                      otherWord: edit.otherWord(in: settings.dictionaryEntries, editing: entry.id))
            HStack(spacing: 14) {
                Spacer()
                Button("Cancel", action: cancelEdit).buttonStyle(.settingsText)
                Button("Save", action: save).buttonStyle(.settingsPrimary).disabled(problem != nil)
            }
        }
        .onExitCommand(perform: cancelEdit)
        // An empty "hears" field means a plain word, not an unfinished correction.
        .onChange(of: edit.heard) { _, heard in edit.isCorrection = !DictionaryEntry.trimmed(heard).isEmpty }
    }

    private func save() {
        guard let id = editingID, edit.problem(in: settings.dictionaryEntries, editing: id) == nil else { return }
        let (word, heard) = edit.pair
        settings.updateDictionaryEntry(id: id, word: word, correction: heard)
        cancelEdit()
    }

    private func cancelEdit() {
        editingID = nil
        edit = WordDraft()
    }

    // MARK: Deleting and undo

    private func remove(_ ids: Set<String>) {
        let words = RemovedWords(ids, from: settings.dictionaryEntries)
        guard !words.items.isEmpty else { return }
        if let editingID, ids.contains(editingID) { cancelEdit() }
        settings.removeDictionaryEntries(ids)
        offerUndo(.words(words))
    }

    private func offerUndo(_ what: Removed) {
        removed = what
        undoManager?.registerUndo(withTarget: settings) { settings in
            MainActor.assumeIsolated { Self.bringBack(what, in: settings) }
        }
        undoManager?.setActionName(String(localized: "Delete"))
    }

    /// Harmless when it has happened already, so the bar and ⌘Z don't need to know of each other.
    static func bringBack(_ what: Removed, in settings: OLIVSettings) {
        switch what {
        case .words(let words): settings.dictionaryEntries = words.restored(to: settings.dictionaryEntries)
        case .snippet(let spoken, let text):
            if settings.legacySnippets[spoken] == nil { settings.legacySnippets[spoken] = text }
        }
    }

    @ViewBuilder
    private var undoBar: some View {
        if let removed {
            HStack(spacing: 16) {
                Group {
                    switch removed {
                    case .words(let words) where words.items.count > 1: Text("Deleted \(words.items.count) words")
                    case .words(let words): Text("Deleted “\(words.items.first?.entry.word ?? "")”")
                    case .snippet(let spoken, _): Text("Deleted “\(spoken)”")
                    }
                }
                .textSize(13).lineLimit(1).truncationMode(.middle)
                Button("Undo") {
                    Self.bringBack(removed, in: settings)
                    self.removed = nil
                }
                .buttonStyle(.settingsText)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(SettingsStyle.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(SettingsStyle.border))
            .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
            .padding(.horizontal, 24).padding(.bottom, 16)
            .task(id: removed) {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                self.removed = nil
            }
        }
    }

    // MARK: Below the list

    private var olderReplacements: some View {
        SettingsCard(title: "Older replacements", subtitle: "From an earlier version. They still work on this Mac.") {
            let spokenKeys = settings.legacySnippets.keys.sorted()
            ForEach(spokenKeys, id: \.self) { spoken in
                if spoken != spokenKeys.first { Divider() }
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: spoken).textSize(13.5)
                        Text(verbatim: settings.legacySnippets[spoken] ?? "")
                            .textSize(12.5).foregroundStyle(SettingsStyle.dim).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button("Delete") {
                        let text = settings.legacySnippets[spoken] ?? ""
                        settings.removeLegacySnippet(spoken: spoken)
                        offerUndo(.snippet(spoken: spoken, text: text))
                    }
                    .buttonStyle(.settingsText).accessibilityLabel("Delete \(spoken)")
                }
            }
        }
    }

    private var learnBox: some View {
        SettingsBox {
            SettingsToggle(title: "Suggest words I had to say again",
                           detail: "Take a text back and say it again within 30 seconds, and OLIV shows the word that changed up here.",
                           isOn: $settings.dictionaryAutoLearn)
            if settings.dictionaryAutoLearn, !settings.historyEnabled {
                HStack(spacing: 12) {
                    SettingsNotice(text: "This needs “Keep the last 10 texts”, which is off.", warning: true)
                    Button("Switch on") { settings.historyEnabled = true }.buttonStyle(.settingsText)
                }
            }
        }
    }

    // MARK: CSV

    private func importCSV(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            message = Self.importCSV(try Data(contentsOf: url), into: settings)
        } catch {
            message = Message(text: String(localized: "Import failed: \(error.localizedDescription)"), warning: true)
        }
    }

    /// Reads the file into the list and says what happened.
    static func importCSV(_ data: Data, into settings: OLIVSettings) -> Message {
        do {
            guard data.count <= DictionaryEntry.maxCSVBytes else {
                throw DictionaryEntry.CSVError.tooLarge(limit: DictionaryEntry.maxCSVBytes)
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return Message(text: String(localized: "OLIV can’t read that file. Save it as CSV UTF-8 and try again."), warning: true)
            }
            let (imported, skipped) = try settings.importDictionaryCSV(text)
            switch (imported, skipped) {
            case (0, 0): return Message(text: String(localized: "There are no words in that file."), warning: true)
            case (0, _): return Message(text: String(localized: "Nothing new: \(skipped) rows were already here or not usable."))
            case (_, 0): return Message(text: String(localized: "Added \(imported) words."))
            default: return Message(text: String(localized: "Added \(imported) words. \(skipped) rows were already here or not usable."))
            }
        } catch let error as DictionaryEntry.CSVError {
            switch error {
            case .empty: return Message(text: String(localized: "There are no words in that file."), warning: true)
            case .badHeader:
                return Message(text: String(localized: "The first line of the file must be “word,correction”."), warning: true)
            case .tooManyRows(let limit):
                return Message(text: String(localized: "Too many words. One file can hold \(limit)."), warning: true)
            case .tooLarge: return Message(text: String(localized: "That file is over 3 MB. Split it and try again."), warning: true)
            }
        } catch {
            return Message(text: String(localized: "Import failed: \(error.localizedDescription)"), warning: true)
        }
    }
}

/// A word, and under it what OLIV hears instead.
private struct WordPair: View {
    let word: String
    let heard: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: word).textSize(13.5, .medium)
                .fixedSize(horizontal: false, vertical: true)
            if let heard, !heard.isEmpty {
                Text("when it hears “\(heard)”").textSize(12.5).foregroundStyle(SettingsStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WordField: View {
    let placeholder: LocalizedStringResource
    @Binding var text: String
    let label: LocalizedStringResource
    let focus: Binding<Bool>
    let submit: () -> Void
    var cancel: (() -> Void)?

    init(_ placeholder: LocalizedStringResource, text: Binding<String>, label: LocalizedStringResource,
         focus: Binding<Bool>, submit: @escaping () -> Void, cancel: (() -> Void)? = nil) {
        self.placeholder = placeholder
        _text = text
        self.label = label
        self.focus = focus
        self.submit = submit
        self.cancel = cancel
    }

    var body: some View {
        OLIVTextField(label: String(localized: label), text: $text, prompt: String(localized: placeholder),
                      fill: SettingsStyle.canvas, border: SettingsStyle.border, maxLines: 3, singleLine: true,
                      focus: focus, onSubmit: submit, onCancel: cancel)
    }
}

/// Why a word can't be saved, or something worth knowing before it is.
private struct DraftNote: View {
    let problem: WordDraft.Problem?
    let isLong: Bool
    let otherWord: String?

    var body: some View {
        switch problem {
        case .noLetters: note("A word needs at least one letter or number.")
        case .tooLong: note("Too long. A word can have up to \(DictionaryEntry.maxFieldLength) characters.")
        case .alreadyThere: note("You already have this word.")
        case .incomplete: EmptyView()
        case nil:
            if let otherWord {
                note("OLIV already types “\(otherWord)” when it hears this.")
            } else if isLong {
                note("Long, but it will work.")
            }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).textSize(12.5).foregroundStyle(SettingsStyle.warning)
            .fixedSize(horizontal: false, vertical: true)
    }
}
