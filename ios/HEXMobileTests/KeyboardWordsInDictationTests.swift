import UIKit
import XCTest
@testable import HEX

/// Labs › Keyboard words in dictation: the words the keys learned join dictation's
/// recognition hints (`KeyboardWordsInDictationSettings`), the hundred a hint serves best.
@MainActor
final class KeyboardWordsInDictationTests: XCTestCase {
    /// The day the store and the settings read, moved by hand.
    private final class Clock: @unchecked Sendable {
        var day = 20_800
        var time: TimeInterval { TimeInterval(day) * 86_400 + 3_600 }
    }

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var clock: Clock!

    override func setUp() async throws {
        suiteName = "KeyboardWordsInDictationTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        clock = Clock()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func settings(common: Set<String> = []) -> KeyboardWordsInDictationSettings {
        let clock = clock!
        return KeyboardWordsInDictationSettings(defaults: defaults, isCommon: { common.contains($0) }, now: { clock.time })
    }

    private func store(language: String? = nil) -> LearnedWordsStore {
        let store = LearnedWordsStore(defaults: defaults, language: language)
        let clock = clock!
        store.now = { clock.time }
        return store
    }

    private func learn(_ words: [String], language: String? = nil) {
        let store = store(language: language)
        for word in words { store.learn(word) }
    }

    /// `word` typed on each of the next `days` days.
    private func use(_ word: String, days: Int, language: String? = nil) {
        for _ in 0..<days {
            clock.day += 1
            XCTAssertTrue(store(language: language).noteUsed(word), word)
        }
    }

    private func uses(_ listKey: String = LearnedWordsStore.defaultsKey) -> [String: LearnedWordsStore.Use] {
        LearnedWordsStore.uses(in: defaults, for: listKey)
    }

    func testOffByDefaultAndNothingIsHintedOrCountedWhileOff() {
        learn(["moonquill"])
        XCTAssertFalse(settings().isEnabled)
        XCTAssertEqual(settings().activeWords, [])
        clock.day += 1
        XCTAssertFalse(store().noteUsed("moonquill"), "off: no use is counted")
        XCTAssertNil(defaults.object(forKey: "keyboard.learnedWords.uses"), "and nothing is written")
        XCTAssertEqual(store().words, ["moonquill"], "the list itself is as it was")

        settings().isEnabled = true
        XCTAssertEqual(defaults.object(forKey: "experiments.keyboardWordsInDictation") as? Bool, true)
        XCTAssertEqual(settings().activeWords, ["moonquill"], "a word learned before the switch is hinted too")
        XCTAssertTrue(store().noteUsed("moonquill"))
        XCTAssertEqual(uses(), ["moonquill": .init(score: 1, day: clock.day)])

        // Learn how I type off: a keep still learns the word, and nothing more is stored about either.
        TypingJournalSettings(defaults: defaults).isEnabled = false
        clock.day += 1
        learn(["zephyrterm"])
        XCTAssertFalse(store().noteUsed("moonquill"))
        XCTAssertEqual(uses(), ["moonquill": .init(score: 1, day: clock.day - 1)])
        XCTAssertEqual(settings().activeWords, ["moonquill", "zephyrterm"], "still hinted, the counted word first")
    }

    func testWordsNoDictionaryKnowsGoBeforeTheOnesOneDoesHoweverMuchEitherIsUsed() {
        settings().isEnabled = true
        learn(["casa", "moonquill", "zephyrterm", "house", "brindlewick"])
        XCTAssertEqual(
            settings(common: ["casa", "house"]).words,
            ["brindlewick", "zephyrterm", "moonquill", "house", "casa"],
            "a speech model knows a dictionary's words: yours go first, and of words used alike the one learned last"
        )
        use("casa", days: 5)
        XCTAssertEqual(
            settings(common: ["casa", "house"]).words,
            ["brindlewick", "zephyrterm", "moonquill", "casa", "house"],
            "use orders a dictionary's words among themselves, never ahead of yours"
        )
    }

    func testTheWordsYouUseMostLatelyGoFirst() {
        settings().isEnabled = true
        learn(["moonquill", "zephyrterm", "brindlewick"])
        XCTAssertEqual(uses()["moonquill"], .init(score: LearnedWordsStore.Use.learned, day: clock.day), "a word starts as one used on three days")
        XCTAssertEqual(settings().words, ["brindlewick", "zephyrterm", "moonquill"], "used alike: the one learned last")

        use("moonquill", days: 4)
        XCTAssertFalse(store().noteUsed("Moonquill"), "once a day, however often it is typed")
        XCTAssertFalse(store().noteUsed("neverlearned"), "and only a learned word")
        XCTAssertEqual(uses().count, 3)
        XCTAssertTrue(store().noteUsed("zephyrterm"))
        XCTAssertEqual(settings().words, ["moonquill", "zephyrterm", "brindlewick"], "four days of use, one, none")
        XCTAssertEqual(uses()["moonquill"]!.score(on: clock.day), 6.60, accuracy: 0.01, "three, and four days each worth a little less a day on")

        // Three months without it, and a word that has only just been learned goes ahead of it.
        clock.day += 90
        XCTAssertEqual(uses()["moonquill"]!.score(on: clock.day), 0.825, accuracy: 0.001, "half every thirty days")
        learn(["brandnew"])
        XCTAssertEqual(settings().words, ["brandnew", "moonquill", "zephyrterm", "brindlewick"], "a new word is hinted at once")
        // And it keeps its place only if it is used: a month and a half on, a word typed twice since is ahead.
        clock.day += 44
        use("brindlewick", days: 2)
        XCTAssertEqual(settings().words.prefix(2), ["brindlewick", "brandnew"])
    }

    func testAtMostAHundredAndTheLeastUsedAreLeftOut() {
        settings().isEnabled = true
        let words = (0..<150).map(Self.ownWord)
        learn(words + ["casa"])
        clock.day += 1
        XCTAssertTrue(store().noteUsed(words[10]))
        XCTAssertTrue(store().noteUsed(words[20]))
        let hinted = settings(common: ["casa"]).words
        XCTAssertEqual(hinted.count, 100)
        XCTAssertEqual(Array(hinted.prefix(2)), [words[20], words[10]], "the two you went on using, though among the first learned")
        XCTAssertEqual(hinted[2], words[149])
        XCTAssertEqual(hinted.last, words[52], "then the ones learned last, as far as the hundred go")
        XCTAssertFalse(hinted.contains("casa"), "a hundred of your own leave no room for a dictionary's word")
    }

    func testUsesAreKeptForFiveHundredWordsAList() {
        settings().isEnabled = true
        let words = (0..<(LearnedWordsStore.maxUses + 10)).map(Self.ownWord)
        learn(words)
        XCTAssertEqual(uses().count, LearnedWordsStore.maxUses)
        clock.day += 1
        let dropped = try! XCTUnwrap(words.first { uses()[$0] == nil })
        XCTAssertTrue(store().noteUsed(dropped), "a word past the limit is counted again when it is used")
        XCTAssertEqual(uses().count, LearnedWordsStore.maxUses)
        XCTAssertNotNil(uses()[dropped], "and the least used of the rest gives it its place")
        XCTAssertEqual(store().words.count, words.count, "the words themselves all stay")
    }

    /// A made-up word for `n`, one a person could say (no letter three times running) and
    /// never the same twice.
    private static func ownWord(_ n: Int) -> String {
        let consonants = Array("bcdfgklmnprstvz")
        let vowels = Array("aeiou")
        func syllable(_ i: Int) -> String { String([consonants[i % 15], vowels[(i / 15) % 5]]) }
        return "own" + syllable(n % 75) + syllable(n / 75)
    }

    /// `n` as letters only, since vocabulary terms here are letters.
    private static func letters(_ n: Int) -> String {
        var rest = n
        var out = ""
        repeat {
            out.append(Character(UnicodeScalar(UInt8(ascii: "a") + UInt8(rest % 26))))
            rest /= 26
        } while rest > 0
        return out
    }

    /// A dictionary that knows only the words it is given.
    private final class Checker: TextChecking {
        var valid: Set<String> = []
        func isWordValid(_ word: String) -> Bool { valid.contains(word.lowercased()) }
        func guesses(for word: String) -> [String] { [] }
        func completions(for prefix: String) -> [String] { [] }
    }

    func testTwoLetterTokensAreNoHint() {
        learn(["zq", "o'k", "moonquill"])
        XCTAssertEqual(settings().words, ["moonquill"], "three letters or more, whatever joins them")
    }

    func testTokensNobodySaysAreNoHint() {
        for token in ["tmb", "xq", "dsp", "kkk", "jajaja", "jaja", "ajaja", "jajaj", "hehe", "hahaha", "jijiji", "holaaa", "siii", "nooo", "mp3", "555"] {
            XCTAssertFalse(KeyboardWordsInDictationSettings.looksSpoken(token), token)
        }
        for word in ["moonquill", "pepe", "lulu", "hija", "gym", "flynn", "aha", "eje", "o'brien", "ñandú", "привет", "γεια", "tranqui", "finde", "llama"] {
            XCTAssertTrue(KeyboardWordsInDictationSettings.looksSpoken(word), word)
        }
        learn(["tmb", "moonquill", "jajaja", "holaaa", "tranqui", "xq"])
        XCTAssertEqual(settings().words, ["tranqui", "moonquill"], "an abbreviation, a laugh and a stretched word take no place")
    }

    func testEachLanguagesListIsReadWhenLearnedSeparately() {
        settings().isEnabled = true
        learn(["shared"])
        learn(["moonquill", "zephyrterm"], language: "en")
        learn(["brindlewick"], language: "es")
        XCTAssertEqual(settings().words, ["shared"], "one list while Learn each language separately is off")
        TypingJournalSettings(defaults: defaults).learnsPerLanguage = true
        // Each language's list starts from the shared words, with no use of them yet.
        XCTAssertEqual(settings().words, ["brindlewick", "zephyrterm", "moonquill", "shared"])
        use("shared", days: 4, language: "es")
        XCTAssertEqual(settings().words.first, "shared", "a word on two lists counts where it is used most")
        XCTAssertNotNil(uses("keyboard.learnedWords.es")["shared"])
        XCTAssertNil(uses("keyboard.learnedWords.en")["shared"])
    }

    func testDeleteWhatHexLearnedLeavesNothingToHintAndNoUses() {
        settings().isEnabled = true
        learn(["moonquill"])
        learn(["brindlewick"], language: "es")
        XCTAssertNotNil(defaults.object(forKey: "keyboard.learnedWords.uses"))
        XCTAssertNotNil(defaults.object(forKey: "keyboard.learnedWords.es.uses"))
        TypingJournalSettings(defaults: defaults).eraseLearnedWords()
        XCTAssertEqual(settings().words, [])
        XCTAssertNil(defaults.object(forKey: "keyboard.learnedWords.uses"))
        XCTAssertNil(defaults.object(forKey: "keyboard.learnedWords.es.uses"))
    }

    func testWordsTheBundledTypingModelsKnowWaitBehindYourOwn() throws {
        try XCTSkipIf(TypingDecoderModel.bundled("en") == nil || TypingDecoderModel.bundled("es") == nil, "no typing models in this build")
        learn(["moonquill", "house", "casa", "zephyrterm"])
        XCTAssertEqual(
            KeyboardWordsInDictationSettings(defaults: defaults).words,
            ["zephyrterm", "moonquill", "casa", "house"],
            "English's and Spanish's models know house and casa"
        )
    }

    // MARK: The keys count the use

    func testTypingOrSwipingALearnedWordCountsADayOfUseWhereLearnHowITypeMayLearn() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("keyboard-words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journalSettings = TypingJournalSettings(defaults: defaults)
        journalSettings.isEnabled = true
        let journal = TypingJournal(directory: directory, settings: journalSettings)
        settings().isEnabled = true
        let learnedOn = clock.day
        /// The day "moonquill" was last counted after "send moonquill now " is typed, or it is swiped, a day after it was learned.
        func lastUse(journal: TypingJournal?, secure: Bool = false, swiped: Bool = false) -> Int? {
            defaults.removeObject(forKey: LearnedWordsStore.defaultsKey)
            defaults.removeObject(forKey: "keyboard.learnedWords.uses")
            clock.day = learnedOn
            let store = store()
            store.learn("moonquill")
            clock.day += 1
            let target = FixtureTextTarget()
            target.autocapitalizationType = UITextAutocapitalizationType.none
            target.isSecureTextEntry = secure
            let checker = Checker()
            checker.valid = ["send", "now"]
            let engine = FullKeyboardEngine(
                suggestionExecution: .immediate, target: target, autocorrect: AutocorrectEngine(checker: checker, learnedWords: store)
            )
            engine.width = 393
            engine.journal = journal
            engine.configureForField()
            if swiped {
                engine.ownWordSwiped("moonquill")
            } else {
                for ch in "send moonquill now " {
                    guard let key = engine.layout.key(ch == " " ? .space : .character(String(ch))) else { continue }
                    engine.touchBegan(id: 1, at: CGPoint(x: key.frame.midX, y: key.frame.midY))
                    engine.touchEnded(id: 1, at: CGPoint(x: key.frame.midX, y: key.frame.midY))
                }
                XCTAssertEqual(target.text, "send moonquill now ")
            }
            return uses()["moonquill"]?.day
        }
        XCTAssertEqual(lastUse(journal: journal), learnedOn + 1, "typed and left as it is: a day of use")
        XCTAssertEqual(lastUse(journal: journal, swiped: true), learnedOn + 1, "swiped: the same")
        XCTAssertEqual(lastUse(journal: nil), learnedOn, "Learn how I type off: nothing new is stored")
        XCTAssertEqual(lastUse(journal: nil, swiped: true), learnedOn)
        XCTAssertEqual(lastUse(journal: journal, secure: true), learnedOn, "never from a secure field")
        XCTAssertEqual(lastUse(journal: journal, secure: true, swiped: true), learnedOn)
    }

    // MARK: Dictation's hints

    func testHintsPutYourListThenLearnedFixesThenTheKeysWords() {
        let hints = DictationCorrections.recognitionHints(
            vocabulary: ["OpenCode", "Claude"],
            corrections: [DictationCorrection(heard: "hacks", meant: "Hex")],
            keyboardWords: ["moonquill", "opencode", "hex", "zephyrterm"]
        )
        XCTAssertEqual(hints, ["OpenCode", "Claude", "Hex", "moonquill", "zephyrterm"], "a word listed already keeps its listed spelling")
    }

    func testTheKeysWordsNeverCrowdOutYourList() {
        let vocabulary = (0..<99).map { "Term\(Self.letters($0))" }
        let hints = DictationCorrections.recognitionHints(
            vocabulary: vocabulary, corrections: [], keyboardWords: ["moonquill", "zephyrterm"]
        )
        XCTAssertEqual(hints.count, 100)
        XCTAssertEqual(Array(hints.prefix(99)), vocabulary)
        XCTAssertEqual(hints.last, "moonquill")
    }

    func testADictationCarriesTheKeysWordsAsHintsOnly() {
        learn(["moonquill", "claude"])
        let vocabulary = CustomVocabularySettings(defaults: defaults)
        vocabulary.isEnabled = true
        vocabulary.terms = ["Claude"]
        var preferences = DictationPipeline.Preferences.current(style: .verbatim, vocabulary: vocabulary, keyboardWords: settings())
        XCTAssertEqual(preferences.keyboardWords, [], "off: dictation is as before")
        XCTAssertEqual(preferences.recognitionHints, ["Claude"])

        settings().isEnabled = true
        preferences = DictationPipeline.Preferences.current(style: .verbatim, vocabulary: vocabulary, keyboardWords: settings())
        XCTAssertEqual(preferences.keyboardWords, ["claude", "moonquill"])
        XCTAssertEqual(preferences.recognitionHints, ["Claude", "moonquill"])
        // The keys keep a word in lowercase, so it never spells a transcript: only your list does.
        let pipeline = DictationPipeline(preferences: preferences, language: "en-US")
        XCTAssertEqual(pipeline.format("Moonquill met claude.", language: "en-US"), "Moonquill met Claude.")
    }
}
