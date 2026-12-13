import Foundation

/// Labs › Keyboard words in dictation, in the shared App Group so in-keyboard dictation reads
/// it too. Off by default. While it is on, the words the keys learned from you
/// (`LearnedWordsStore`: a word you kept over an autocorrection, or one no dictionary knows
/// that you typed and left to stand in three sessions) join dictation's recognition hints,
/// after Custom vocabulary's terms and the learned fixes' meant words and within the same
/// limit of 100 (`DictationCorrections.recognitionHints`). They are hints only: the keys keep
/// a word in lowercase, so it never rewrites a transcript's spelling as a vocabulary term does.
///
/// The keys may hold 10,000 words and a dictation takes 100 hints, so the words are ranked by
/// how well a hint would serve each, afresh every time a dictation starts:
/// - A word no bundled typing model has goes before every word one has: a speech model
///   already knows a dictionary's words, and a name or a word of your own is what it gets wrong.
/// - Then the word you use most, lately (`LearnedWordsStore.Use`): a day of use for each day
///   you type or swipe it, worth half after 30 days, and a word just learned starts as one
///   used on three days. So a new word is hinted at once, and keeps its place only if you go
///   on using it.
/// - Then the word learned last.
/// A token nobody says is no hint at all (`looksSpoken`): "tmb" and "jajaja" can't be heard,
/// and "holaaa" would be written where you said "hola".
nonisolated struct KeyboardWordsInDictationSettings {
    static let enabledKey = "experiments.keyboardWordsInDictation"
    /// The fewest letters and digits of a word worth a hint: a two-letter token says too little.
    static let minimumLetters = 3
    /// The best-ranked words looked up in the typing models at most, so a long list of
    /// dictionary words costs a dictation's start no more than a short one.
    static let scanLimit = 1_000

    private let defaults: UserDefaults?
    private let isCommon: @Sendable (String) -> Bool
    private let now: @Sendable () -> TimeInterval

    /// `isCommon` says whether a word is one a dictionary has, and `now` the time; tests pass
    /// their own.
    init(
        defaults: UserDefaults? = KeyboardBridge.sharedDefaults,
        isCommon: (@Sendable (String) -> Bool)? = nil,
        now: (@Sendable () -> TimeInterval)? = nil
    ) {
        self.defaults = defaults
        self.isCommon = isCommon ?? Self.isInATypingModel
        self.now = now ?? { Date().timeIntervalSince1970 }
    }

    var isEnabled: Bool {
        get { defaults?.bool(forKey: Self.enabledKey) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Self.enabledKey) }
    }

    /// Empty while the experiment is off, so dictation stays exactly as it is today.
    var activeWords: [String] {
        isEnabled ? words : []
    }

    /// The learned words to hint, best first and at most 100 (the ranking above). With Learn
    /// each language separately on every language's list is read, and a word on several
    /// counts where it is used most.
    var words: [String] {
        guard let defaults else { return [] }
        let today = Int((now() / 86_400).rounded(.down))
        /// How much each word is used, and how near the end of its list it is (0: learned last).
        var found: [String: (score: Double, depth: Int)] = [:]
        for key in listKeys(defaults) {
            guard let list = Self.list(defaults, key) else { continue }
            let uses = LearnedWordsStore.uses(in: defaults, for: key)
            for (depth, word) in list.reversed().enumerated() {
                let score = uses[word]?.score(on: today) ?? 0
                if let had = found[word], (had.score, -had.depth) >= (score, -depth) { continue }
                found[word] = (score, depth)
            }
        }
        let ranked = found.sorted {
            ($0.value.score, -$0.value.depth, $1.key) > ($1.value.score, -$1.value.depth, $0.key)
        }
        let limit = CustomVocabularySettings.maxTermCount
        var own: [String] = []
        var common: [String] = []
        for (word, _) in ranked.prefix(Self.scanLimit) where own.count < limit {
            guard word.count <= CustomVocabularySettings.maxTermLength,
                  VocabularySpelling.normalizedKey(word).count >= Self.minimumLetters,
                  Self.looksSpoken(word) else { continue }
            if !isCommon(word) {
                own.append(word)
            } else if common.count < limit {
                common.append(word)
            }
        }
        return Array((own + common).prefix(limit))
    }

    /// Whether `word` looks like one said aloud, so worth listening for. Not a word with a
    /// letter three times running ("holaaa", "siii": said, it is the word without them, and a
    /// hint would have dictation write the long one). And, in Latin letters, not one without a
    /// vowel ("tmb", "xq", "kkk": an abbreviation is read out as its word) or made of one
    /// laugh over and over ("jajaja", "hehe", "ajaja"). A word in other letters is taken as said.
    static func looksSpoken(_ word: String) -> Bool {
        let letters = Array(
            word.lowercased().folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.filter { $0.properties.isAlphabetic }
        )
        guard !letters.isEmpty else { return false }
        for i in letters.indices.dropFirst(2) where letters[i] == letters[i - 1] && letters[i] == letters[i - 2] {
            return false
        }
        guard letters.allSatisfy(\.isASCII) else { return true }
        func isVowel(_ letter: Unicode.Scalar) -> Bool { "aeiou".unicodeScalars.contains(letter) }
        guard letters.contains(where: { isVowel($0) || $0 == "y" }) else { return false }
        // A laugh: "ja" or "ha" (with any vowel) twice or more, with or without a vowel before
        // it and a j or h after.
        var laugh = letters[...]
        if let first = laugh.first, isVowel(first) { laugh = laugh.dropFirst() }
        if laugh.count % 2 == 1, let last = laugh.last, last == "j" || last == "h" { laugh = laugh.dropLast() }
        let syllables = Array(laugh)
        if syllables.count >= 4, syllables.count % 2 == 0, syllables[0] == "j" || syllables[0] == "h", isVowel(syllables[1]),
           syllables.indices.allSatisfy({ syllables[$0] == syllables[$0 % 2] }) {
            return false
        }
        return true
    }

    /// Where the lists the keys add to now are stored: each language's own while Learn each
    /// language separately is on and one has been made, else the shared one.
    private func listKeys(_ defaults: UserDefaults) -> [String] {
        if TypingJournalSettings(defaults: defaults).learnsPerLanguage {
            let scoped = defaults.dictionaryRepresentation().keys
                .filter { LearnedWordsStore.isScopedKey($0) && !$0.hasSuffix(".pending") && !$0.hasSuffix(".uses") }
                .filter { Self.list(defaults, $0) != nil }
                .sorted()
            if !scoped.isEmpty { return scoped }
        }
        return [LearnedWordsStore.defaultsKey]
    }

    private static func list(_ defaults: UserDefaults, _ key: String) -> [String]? {
        guard let data = defaults.data(forKey: key), data.count <= LearnedWordsStore.maxBytes,
              let words = try? JSONDecoder().decode([String].self, from: data), !words.isEmpty else { return nil }
        return words
    }

    /// Whether any typing model this build ships has `word`: a dictionary word in one of the
    /// keyboard's languages, which speech recognition knows without a hint.
    private static let isInATypingModel: @Sendable (String) -> Bool = { word in
        let lower = word.lowercased()
        return typingModels.contains { $0.index(of: lower) != nil }
    }

    /// Every `.hextm` in the keyboard's bundle, mapped on first use (clean pages a lookup
    /// touches, as the keys map them). The app finds them inside the embedded keyboard.
    private static let typingModels: [TypingDecoderModel] = {
        var bundles = [Bundle.main]
        if let plugins = Bundle.main.builtInPlugInsURL,
           let keyboard = Bundle(url: plugins.appendingPathComponent("HEXKeyboard.appex")) {
            bundles.append(keyboard)
        }
        for bundle in bundles {
            let urls = bundle.urls(forResourcesWithExtension: "hextm", subdirectory: nil) ?? []
            let models = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { TypingDecoderModel(url: $0) }
            if !models.isEmpty { return models }
        }
        return []
    }()
}
