import Foundation
import os

/// Scribe writes a word it hears in another language than the sentence's between quotation
/// marks (`Te mando el "link" del "meeting"`), and has no setting for it. Nobody dictating
/// asked for them, so they are taken off here, and only they are.
///
/// A pair of marks is looked at when what it holds is one to three plain words starting in
/// lower case. That alone leaves what someone said (`dijo: "No voy"`) and titles
/// (`"Rayuela"`) as the service wrote them. Then the words decide: the marks go when one of
/// them is no word of the sentence's language, or is a word there and plainly more usual in
/// another of the languages dictated in ("software", "show" in Spanish). A word of the
/// sentence's own language quoted to talk about it keeps its marks (`la palabra "che"`).
///
/// What is a word of which language is read from the keyboard's typing models and word
/// lists (`BundledLanguageWords`), mapped files a lookup bisects. A sentence's language is
/// the one most of its other words are more usual in. Where the build has no words for the
/// sentence's language, the marks round every such pair go.
nonisolated enum BorrowedWordQuotes {
    /// The most words a pair of quotation marks may hold and still be taken off.
    static let maxWords = 3
    /// How much more usual a word must be in one language than in another, in nats of the
    /// models' costs (2.7 times), to count as that language's: for a sentence's vote, and
    /// for a quoted word both languages have.
    static let margin = 1.0
    private static let marks: [(open: Character, close: Character)] = [("\"", "\""), ("“", "”"), ("«", "»")]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", "\n"]

    /// `languages` are the ones dictated in (ISO 639 codes or BCP 47 identifiers), the
    /// dictation's own first.
    static func removed(from text: String, languages: [String], words: LanguageWords = .bundled) -> String {
        let spans = spans(in: text)
        guard !spans.isEmpty else { return text }
        var seen = Set<String>()
        let codes = languages
            .map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 }
            .filter { seen.insert($0).inserted }
        let known = codes.filter(words.has)
        // Where each pair closes, by where it opens: a sentence's words are read past them.
        let pairs = Dictionary(uniqueKeysWithValues: spans.map { ($0.open, $0.close) })
        var homes: [String.Index: String?] = [:]
        var whole: String??
        var dropped = Set<String.Index>()
        for span in spans {
            if !known.isEmpty {
                let sentence = sentence(around: span, in: text)
                let home: String?
                if let cached = homes[sentence.lowerBound] {
                    home = cached
                } else {
                    var found = language(of: text[sentence], outside: pairs, among: known, words)
                    if found == nil {
                        if whole == nil {
                            whole = .some(language(of: text[...], outside: pairs, among: known, words))
                        }
                        found = whole ?? nil
                    }
                    // Nothing else to go by: the dictation's own language, when it has words here.
                    if found == nil, let first = codes.first, known.contains(first) { found = first }
                    homes.updateValue(found, forKey: sentence.lowerBound)
                    home = found
                }
                if let home, !span.words.contains(where: { isBorrowed($0, home: home, among: known, words) }) {
                    continue
                }
            }
            dropped.insert(span.open)
            dropped.insert(span.close)
        }
        guard !dropped.isEmpty else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for index in text.indices where !dropped.contains(index) {
            result.append(text[index])
        }
        return result
    }

    /// A pair of marks holding one to three plain words, with the words as the lists spell them.
    private struct Span {
        let open: String.Index
        let close: String.Index
        let words: [String]
    }

    /// Pairs are read in order from the start, and a mark with no partner is left where it
    /// is (the live words stop mid-sentence). The words between two quotations are never a
    /// pair's own, since a space follows the mark that would open them.
    private static func spans(in text: String) -> [Span] {
        var found: [Span] = []
        for marks in marks {
            var rest = text[...]
            while let open = rest.firstIndex(of: marks.open) {
                let after = rest[rest.index(after: open)...]
                guard let close = after.firstIndex(of: marks.close) else { break }
                if let words = plainWords(after[..<close]) {
                    found.append(Span(open: open, close: close, words: words))
                }
                rest = rest[rest.index(after: close)...]
            }
        }
        return found.sorted { $0.open < $1.open }
    }

    private static func plainWords(_ held: Substring) -> [String]? {
        guard let first = held.first, first.isLowercase else { return nil }
        let words = held.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count <= maxWords, words.allSatisfy({ word in
            word.contains(where: \.isLetter)
                && word.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "'" || $0 == "’" }
        }) else { return nil }
        return words.map(spelling)
    }

    /// A word as the lists have it: lower case, composed, with a straight apostrophe.
    private static func spelling(_ word: Substring) -> String {
        word.lowercased().precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")
    }

    private static func sentence(around span: Span, in text: String) -> Range<String.Index> {
        let start = text[..<span.open].lastIndex(where: sentenceEnds.contains).map(text.index(after:)) ?? text.startIndex
        let end = text[span.close...].firstIndex(where: sentenceEnds.contains) ?? text.endIndex
        return start..<end
    }

    /// The language most of `stretch`'s words outside the quoted pairs are plainly more usual
    /// in; nil when none leads. A word every language has at about the same cost ("a", "me")
    /// says nothing.
    private static func language(
        of stretch: Substring, outside pairs: [String.Index: String.Index], among known: [String], _ words: LanguageWords
    ) -> String? {
        var votes = [Int](repeating: 0, count: known.count)
        var index = stretch.startIndex
        var word = ""
        func count() {
            defer { word = "" }
            guard word.contains(where: \.isLetter) else { return }
            let spelled = spelling(word[...])
            var best: (language: Int, cost: Double)?
            var next = Double.infinity
            for (language, code) in known.enumerated() {
                guard let cost = words.cost(spelled, code) else { continue }
                if let leader = best, cost >= leader.cost {
                    next = min(next, cost)
                } else {
                    next = best?.cost ?? next
                    best = (language, cost)
                }
            }
            if let best, next - best.cost >= margin { votes[best.language] += 1 }
        }
        while index < stretch.endIndex {
            if let close = pairs[index] {
                count()
                index = stretch.index(after: close)
                continue
            }
            let character = stretch[index]
            if character.isLetter || character.isNumber || character == "'" || character == "’" {
                word.append(character)
            } else {
                count()
            }
            index = stretch.index(after: index)
        }
        count()
        guard let most = votes.max(), most > 0, votes.filter({ $0 == most }).count == 1 else { return nil }
        return votes.firstIndex(of: most).map { known[$0] }
    }

    /// Whether `word` is another language's in a sentence written in `home`: no word of
    /// `home`, or one that another of the languages uses plainly more.
    private static func isBorrowed(_ word: String, home: String, among known: [String], _ words: LanguageWords) -> Bool {
        guard let own = words.cost(word, home) else { return true }
        let elsewhere = known.filter { $0 != home }.compactMap { words.cost(word, $0) }.min()
        guard let elsewhere else { return false }
        return own - elsewhere >= margin
    }
}

/// What the iPhone knows of each language's words.
nonisolated struct LanguageWords: Sendable {
    /// Whether there are words for the language (an ISO 639 code) at all.
    var has: @Sendable (_ language: String) -> Bool
    /// How unusual `word` (lower case) is in the language, as -ln of its share of the
    /// language's text; nil when it is no word there.
    var cost: @Sendable (_ word: String, _ language: String) -> Double?

    static let bundled = LanguageWords(
        has: { BundledLanguageWords.lists(for: $0) != nil },
        cost: { BundledLanguageWords.lists(for: $1)?.cost(of: $0) }
    )
}

/// Each language's words as the keyboard ships them: its typing models (`es.hextm`, and a
/// variant such as `es-vos.hextm`) and the lists of real words beside them (`en.valid`).
/// Mapped on first use and bisected in place, so a lookup costs the clean pages it touches;
/// the app finds the files inside the embedded keyboard.
nonisolated enum BundledLanguageWords {
    /// What a word costs that only a list has: lists carry no frequency, and hold the words
    /// too rare for the model.
    static let listedCost = 16.0

    struct Lists: Sendable {
        let models: [TypingDecoderModel]
        let lists: [HexWordList]

        func cost(of word: String) -> Double? {
            var best: Double?
            for model in models {
                guard let index = model.index(of: word) else { continue }
                best = min(best ?? .infinity, model.unigramCost(index))
            }
            if let best { return best }
            return lists.contains { $0.contains(word) } ? BundledLanguageWords.listedCost : nil
        }
    }

    static func lists(for language: String) -> Lists? {
        loaded.withLock { loaded in
            if let cached = loaded[language] { return cached }
            let found = load(language)
            loaded.updateValue(found, forKey: language)
            return found
        }
    }

    private static let loaded = OSAllocatedUnfairLock<[String: Lists?]>(initialState: [:])

    private static func load(_ language: String) -> Lists? {
        var bundles = [Bundle.main]
        if let plugins = Bundle.main.builtInPlugInsURL,
           let keyboard = Bundle(url: plugins.appendingPathComponent("HEXKeyboard.appex")) {
            bundles.append(keyboard)
        }
        for bundle in bundles {
            let models = (bundle.urls(forResourcesWithExtension: "hextm", subdirectory: nil) ?? [])
                .filter {
                    let name = $0.deletingPathExtension().lastPathComponent
                    return name == language || name.hasPrefix(language + "-")
                }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .compactMap { TypingDecoderModel(url: $0) }
            guard !models.isEmpty else { continue }
            let lists = models.compactMap { model in
                ["validb", "valid"].lazy
                    .compactMap { bundle.url(forResource: model.name, withExtension: $0) }
                    .first
                    .flatMap { HexWordList(url: $0) }
            }
            return Lists(models: models, lists: lists)
        }
        return nil
    }
}
