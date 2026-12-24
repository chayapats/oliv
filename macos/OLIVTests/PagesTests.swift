// The rules behind the Words, Voice and Settings pages: what can be saved, what
// comes back after a delete, one list of app exceptions, and the key that
// "speak Thai, type English" picks for itself.

import XCTest
@testable import OLIV

@MainActor
final class PagesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var settings: OLIVSettings!
    private var voice: VoiceEditSettings!

    override func setUpWithError() throws {
        suiteName = "oliv.tests.pages.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        settings = OLIVSettings(defaults: defaults, keychain: InMemoryKeychain())
        voice = VoiceEditSettings(defaults: defaults)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: Adding a word

    func testOneFieldTakesAWordOrACorrection() {
        XCTAssertEqual(WordDraft(word: "  Grafana ").pair.word, "Grafana")
        XCTAssertNil(WordDraft(word: "Grafana").pair.heard)
        for typed in ["กราฟาน่า -> Grafana", "กราฟาน่า→Grafana", "กราฟาน่า => Grafana"] {
            let draft = WordDraft(word: typed)
            XCTAssertEqual(draft.pair.heard, "กราฟาน่า", typed)
            XCTAssertEqual(draft.pair.word, "Grafana", typed)
            XCTAssertTrue(draft.isTypedCorrection)
        }
        // With both fields open an arrow is part of the word.
        XCTAssertEqual(WordDraft(word: "a -> b", heard: "x", isCorrection: true).pair.word, "a -> b")
    }

    func testWhatCannotBeSaved() {
        let grafana = DictionaryEntry(id: "1", word: "Grafana", correction: "กราฟาน่า")
        let entries = [grafana, DictionaryEntry(id: "2", word: "บางแค")]
        func problem(_ draft: WordDraft, editing: String? = nil) -> WordDraft.Problem? {
            draft.problem(in: entries, editing: editing)
        }
        XCTAssertEqual(problem(WordDraft(word: "  ")), .incomplete)
        XCTAssertEqual(problem(WordDraft(word: "กราฟาน่า ->")), .incomplete)
        XCTAssertEqual(problem(WordDraft(word: "-> Grafana")), .incomplete)
        XCTAssertEqual(problem(WordDraft(word: "Grafana", isCorrection: true)), .incomplete)
        XCTAssertEqual(problem(WordDraft(word: "!?")), .noLetters)
        XCTAssertEqual(problem(WordDraft(word: String(repeating: "ก", count: 101))), .tooLong)
        XCTAssertEqual(problem(WordDraft(word: "บางแค")), .alreadyThere)
        XCTAssertEqual(problem(WordDraft(word: "กราฟาน่า -> grafana")), .alreadyThere)
        // Another way of hearing the same word is fine, and so is the entry itself.
        XCTAssertNil(problem(WordDraft(word: "กาฟาน่า -> Grafana")))
        XCTAssertNil(problem(WordDraft(grafana), editing: "1"))
        XCTAssertEqual(problem(WordDraft(grafana), editing: "2"), .alreadyThere)
    }

    /// What the page accepts is what the store takes: "Add" never does nothing.
    func testAcceptedDraftsAreAlwaysStored() {
        for typed in ["Grafana", "กราฟาน่า -> Grafana", "กาฟาน่า -> Grafana", "๑๒๓", "C++", String(repeating: "ก", count: 100)] {
            let draft = WordDraft(word: typed)
            XCTAssertNil(draft.problem(in: settings.dictionaryEntries), typed)
            XCTAssertNotNil(settings.addDictionaryEntry(word: draft.pair.word, correction: draft.pair.heard), typed)
        }
    }

    func testWarnsWhenTheSameSoundCorrectsAnotherWord() {
        let entries = [DictionaryEntry(id: "1", word: "Grafana", correction: "กราฟาน่า")]
        XCTAssertEqual(WordDraft(word: "กราฟาน่า -> Graphana").otherWord(in: entries), "Grafana")
        XCTAssertNil(WordDraft(word: "กราฟาน่า -> Graphana").otherWord(in: entries, editing: "1"))
        XCTAssertNil(WordDraft(word: "กาฟาน่า -> Grafana").otherWord(in: entries))
        XCTAssertNil(WordDraft(word: "Grafana").otherWord(in: entries))
        XCTAssertTrue(WordDraft(word: String(repeating: "ก", count: 61)).isLong)
        XCTAssertFalse(WordDraft(word: String(repeating: "ก", count: 60)).isLong)
    }

    // MARK: Deleting and undo

    func testDeletedWordsComeBackWhereTheyWereWithEverythingTheyHad() throws {
        for word in ["หนึ่ง", "Two", "สาม", "Four"] { settings.addDictionaryEntry(word: word, correction: nil) }
        let before = settings.dictionaryEntries
        settings.setDictionaryEntryStarred(id: before[1].id, starred: true)
        settings.setDictionaryEntryEnabled(id: before[3].id, enabled: false)
        let changed = settings.dictionaryEntries
        let ids: Set = [before[1].id, before[3].id]
        let removed = RemovedWords(ids, from: changed)
        settings.removeDictionaryEntries(ids)
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["หนึ่ง", "สาม"])
        WordsPageContent.bringBack(.words(removed), in: settings)
        XCTAssertEqual(settings.dictionaryEntries, changed)
        // Twice is harmless.
        WordsPageContent.bringBack(.words(removed), in: settings)
        XCTAssertEqual(settings.dictionaryEntries, changed)
    }

    func testUndoDoesNotDoubleAWordAddedAgainMeanwhile() {
        let old = settings.addDictionaryEntry(word: "Grafana", correction: nil)!
        let removed = RemovedWords([old.id], from: settings.dictionaryEntries)
        settings.removeDictionaryEntries([old.id])
        let new = settings.addDictionaryEntry(word: "grafana", correction: nil)!
        XCTAssertEqual(removed.restored(to: settings.dictionaryEntries), [new])
    }

    /// Deleting and undoing leaves the server with the word, not without it.
    func testUndoReachesTheServer() async {
        settings.useServer(url: "https://oliv.example.com", key: "oliv-test-key")
        let word = settings.addDictionaryEntry(word: "Grafana", correction: nil)!
        let server = FakeDictionaryServer()
        let sync = DictionarySync(defaults: defaults, autoSync: false, makeRemote: { _ in server })
        sync.attach(to: settings)
        await sync.syncNow()
        let removed = RemovedWords([word.id], from: settings.dictionaryEntries)
        settings.removeDictionaryEntries([word.id])
        await sync.syncNow()
        XCTAssertEqual(server.entries.map(\.word), [])
        WordsPageContent.bringBack(.words(removed), in: settings)
        await sync.syncNow()
        XCTAssertEqual(server.entries.map(\.word), ["Grafana"])
        XCTAssertEqual(settings.dictionaryEntries.map(\.word), ["Grafana"])
    }

    func testAnOlderReplacementComesBackUnlessItWasWrittenAgain() {
        settings.legacySnippets = ["ที่อยู่": "1 ถนนตัวอย่าง"]
        settings.removeLegacySnippet(spoken: "ที่อยู่")
        WordsPageContent.bringBack(.snippet(spoken: "ที่อยู่", text: "1 ถนนตัวอย่าง"), in: settings)
        XCTAssertEqual(settings.legacySnippets, ["ที่อยู่": "1 ถนนตัวอย่าง"])
        settings.legacySnippets = ["ที่อยู่": "ใหม่"]
        WordsPageContent.bringBack(.snippet(spoken: "ที่อยู่", text: "1 ถนนตัวอย่าง"), in: settings)
        XCTAssertEqual(settings.legacySnippets, ["ที่อยู่": "ใหม่"])
    }

    // MARK: Import

    func testImportSaysWhatHappened() {
        func run(_ text: String) -> (WordsPageContent.Message, Int) {
            let before = settings.dictionaryEntries.count
            return (WordsPageContent.importCSV(Data(text.utf8), into: settings), settings.dictionaryEntries.count - before)
        }
        var (message, added) = run("word,correction\nGrafana,กราฟาน่า\nบางแค,\n")
        XCTAssertEqual(added, 2)
        XCTAssertFalse(message.warning)
        (message, added) = run("word,correction\nบางแค,\nKafka,\n")
        XCTAssertEqual(added, 1)
        XCTAssertFalse(message.warning)
        (message, added) = run("word,correction\nKafka,\n")
        XCTAssertEqual(added, 0)
        XCTAssertFalse(message.warning)
        for bad in ["", "ชื่อ,นามสกุล\nก,ข\n"] {
            (message, added) = run(bad)
            XCTAssertEqual(added, 0)
            XCTAssertTrue(message.warning, bad)
        }
        let notText = WordsPageContent.importCSV(Data([0xFF, 0xFE, 0xD8, 0x00]), into: settings)
        XCTAssertTrue(notText.warning)
        let huge = WordsPageContent.importCSV(Data(count: DictionaryEntry.maxCSVBytes + 1), into: settings)
        XCTAssertTrue(huge.warning)
    }

    // MARK: App exceptions

    func testBothOldListsAreOneListAndSpokenWins() {
        settings.addVerbatimApp("com.apple.Terminal")
        settings.addVerbatimApp("com.example.both")
        voice.addTranslationApp("com.apple.mail")
        voice.addTranslationApp("com.example.both")
        let list = AppExceptions(settings: settings, voice: voice)
        XCTAssertEqual(list.rows, [
            .init(bundleID: "com.apple.mail", exception: .english),
            .init(bundleID: "com.apple.terminal", exception: .asSpoken),
            .init(bundleID: "com.example.both", exception: .asSpoken),
        ])
        // Only looking changes nothing that is stored.
        XCTAssertEqual(voice.translationApps, ["com.apple.mail", "com.example.both"])
    }

    func testChangingAndRemovingAnException() {
        let list = AppExceptions(settings: settings, voice: voice)
        list.set(.asSpoken, for: "com.apple.mail")
        XCTAssertEqual(settings.verbatimApps, ["com.apple.mail"])
        list.set(.english, for: "com.apple.mail")
        XCTAssertEqual(settings.verbatimApps, [])
        XCTAssertEqual(voice.translationApps, ["com.apple.mail"])
        list.set(.asSpoken, for: "com.apple.mail")
        XCTAssertEqual(settings.verbatimApps, ["com.apple.mail"])
        XCTAssertEqual(voice.translationApps, [])
        voice.addTranslationApp("com.apple.mail")   // in both, as an older version could leave it
        list.remove("com.apple.mail")
        XCTAssertEqual(list.rows, [])
        XCTAssertEqual(voice.translationApps, [])
    }

    // MARK: Speak Thai, type English

    private var bindings: ShortcutBindings {
        VoiceEditPolicy.bindings(voice.configuration, pushToTalk: settings.activeChords, undo: settings.undoHotkeyChord)
    }

    func testOneClickTurnsTranslationOnWithAKeyThatWorks() {
        voice.setTranslation(true, in: settings)
        XCTAssertEqual(settings.hotkeySecondaryChord, VoiceEditSettings.secondKeySuggestions[0])
        XCTAssertEqual(bindings.translation, settings.hotkeySecondaryChord)
        XCTAssertFalse(bindings.translationPaused)
        // Off again: no second key is left behind that types Thai.
        voice.setTranslation(false, in: settings)
        XCTAssertNil(settings.hotkeySecondaryChord)
        XCTAssertFalse(voice.translateWithSecondary)
    }

    func testTheUsersOwnSecondKeyIsNeverTouched() {
        settings.hotkeySecondaryID = HotkeyKey.f19.id
        voice.setTranslation(true, in: settings)
        XCTAssertEqual(settings.hotkeySecondaryID, HotkeyKey.f19.id)
        voice.setTranslation(false, in: settings)
        XCTAssertEqual(settings.hotkeySecondaryID, HotkeyKey.f19.id)

        // The same keys OLIV would pick, but chosen by the user.
        let own = VoiceEditSettings.secondKeySuggestions[0].id
        settings.hotkeySecondaryID = own
        voice.setTranslation(true, in: settings)
        voice.setTranslation(false, in: settings)
        XCTAssertEqual(settings.hotkeySecondaryID, own)

        // OLIV picked one, the user changed it: that one stays too.
        settings.hotkeySecondaryID = ""
        voice.setTranslation(true, in: settings)
        settings.hotkeySecondaryID = HotkeyKey.f19.id
        voice.setTranslation(false, in: settings)
        XCTAssertEqual(settings.hotkeySecondaryID, HotkeyKey.f19.id)
    }

    func testThePickedKeyIsRememberedAfterARestart() {
        voice.setTranslation(true, in: settings)
        VoiceEditSettings(defaults: defaults).setTranslation(false, in: settings)
        XCTAssertNil(settings.hotkeySecondaryChord)
    }

    func testThePickedKeyAvoidsTheKeysInUse() {
        let suggestions = VoiceEditSettings.secondKeySuggestions
        XCTAssertEqual(VoiceEditSettings.suggestedSecondKey(avoiding: [.default, .defaultUndo]), suggestions[0])
        XCTAssertEqual(VoiceEditSettings.suggestedSecondKey(avoiding: [HotkeyChord(key: .leftOption)]), suggestions[1])
        XCTAssertEqual(VoiceEditSettings.suggestedSecondKey(avoiding: [HotkeyChord(key: .modifierKey(keyCode: 0x3B))]),
                       suggestions[2])
        XCTAssertNil(VoiceEditSettings.suggestedSecondKey(avoiding: [HotkeyChord(key: .modifierKey(keyCode: 0x3B)),
                                                                     HotkeyChord(key: .rightControl)]))
    }

    // MARK: Words for keys and for the model

    func testKeysReadLikeTheKeyboard() {
        XCTAssertEqual(HotkeyChord(key: .f19).keyCapName, "F19")
        XCTAssertTrue(HotkeyChord.default.keyCapName.hasPrefix("⌥ "))
        XCTAssertTrue(HotkeyChord.defaultUndo.keyCapName.hasSuffix(" + Z"))
        XCTAssertEqual(HotkeyChord.defaultUndo.shortName, "⌃⇧Z")
        XCTAssertEqual(HotkeyChord.default.shortName, HotkeyChord.default.keyCapName)
        XCTAssertEqual(HotkeyChord(key: .f19).shortName, "F19")
        XCTAssertEqual(HotkeyKey.regularKey(keyCode: 0x7B, characters: nil).keyCapName, "←")
        for key in HotkeyKey.all where key.isModifier {
            XCTAssertNotEqual(key.keyCapName, key.displayName, "\(key.id) has no symbol")
        }
    }

    func testTheModelIsAnnouncedAsFourPointZero() {
        XCTAssertEqual(ModelStoreState.gigabytes(4_003_594_557), "4.0")
        XCTAssertEqual(ModelStoreState.gigabytes(2_310_000_000), "2.3")
        XCTAssertEqual(ModelStoreState.gigabytes(3_999_999_999), "3.9", "not all here yet")
        let states: [ModelStoreState] = [
            .missing, .downloading(received: 1, total: 2), .paused(received: 1, total: 2), .verifying, .ready,
            .failed(.offline), .failed(.server(503)), .failed(.notEnoughSpace(needed: 5_000_000_000, free: 1_200_000_000)),
            .failed(.damaged), .failed(.cannotWrite),
        ]
        let texts = states.map { $0.text(totalBytes: 4_003_594_557) }
        XCTAssertEqual(Set(texts).count, states.count)
        XCTAssertTrue(texts[7].contains("5.0") && texts[7].contains("1.2"), texts[7])
    }

    func testOldModelsAreOfferedForRemovalOnceX1IsHereOrNeedsTheirSpace() {
        XCTAssertTrue(ModelStore(state: .ready, oldModelsBytes: 6_480_000_000).offersOldModelRemoval)
        XCTAssertFalse(ModelStore(state: .ready).offersOldModelRemoval, "nothing to remove")
        for state in [ModelStoreState.missing, .downloading(received: 1, total: 2), .paused(received: 1, total: 2), .verifying, .failed(.damaged)] {
            XCTAssertFalse(ModelStore(state: state, oldModelsBytes: 6_480_000_000).offersOldModelRemoval, "\(state)")
        }
        let full = ModelStoreState.failed(.notEnoughSpace(needed: 2, free: 1))
        XCTAssertTrue(ModelStore(state: full, oldModelsBytes: 6_480_000_000).offersOldModelRemoval, "they take its space")
        XCTAssertEqual(ModelStoreState.size(6_480_000_000), "6.4 GB")
        XCTAssertEqual(ModelStoreState.size(350_900_000), "350 MB")
        XCTAssertEqual(ModelStoreState.size(5_070), "1 MB")
    }
}
