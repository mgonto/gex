import Foundation

/// Settings › Labs › Swipe in all languages: one keyboard swipes in every chosen language
/// that has a swipe word list, without the space bar's switch. The path is read against each
/// language's typing model (one `SwipeDecoder` each) and their readings are merged here, each
/// weighed by how likely its language is where the word goes.
///
/// Each decoder scores a word as its path's cost plus `lmWeight * -ln P(word | language)`.
/// Merged, a reading also pays `lmWeight * -ln P(language | context)`: the words before the
/// cursor say which language is being typed (one `lean` for each other language, against the
/// keyboard's own), the keyboard's own language (the first chosen) gets a small head start,
/// and the penalty is capped so a path that fits only one language's word still types it
/// mid-sentence in another ("vamos a hacer un deploy"). A word several languages have ("no",
/// "me", "son") keeps the best of its scores.
///
/// Languages are counted from the keyboard's own, 0; the others follow in the order they are
/// read (`SwipeTyping.others`), so `leans[k - 1]` is language k's.
nonisolated enum SwipeLanguageMix {
    /// -ln P for a word a model doesn't have, when another has it.
    static let absentCost = 16.0
    /// The most one word says about a language, in nats.
    static let wordClamp = 1.5
    /// How much each word further back counts against the one after it.
    static let decay = 0.75
    /// Words before the cursor that are read.
    static let contextWords = 6
    /// The most the words together say, in nats.
    static let leanClamp = 6.0
    /// Nats the keyboard's own language starts ahead by.
    static let ownBias = 0.5
    /// The most a reading pays for being in a less likely language, in nats before
    /// `lmWeight`: past a word or two clearly in one language it stops growing, so the path
    /// still decides for a word only another language has. Swiping 1,000 words sampled
    /// from each of two models on QWERTY, 2.2 keeps a sentence in one language within half a
    /// point of that language's own keyboard and reads the first word after a change of
    /// language 87% of the time (about 83% at 3.2, where the sentence in one language loses
    /// nothing).
    static let maxPenalty = 2.2
    /// How much of the language of what was swiped before carries into a place with no
    /// words to go on (an empty field, a new message in the same conversation).
    static let carryShare = 0.8

    /// A reading and the language it was read in.
    struct Reading: Equatable, Sendable {
        var candidate: SwipeDecoder.Candidate
        /// 0 for the keyboard's own language; k when only the k-th other language's model
        /// read it (or read it best).
        var language: Int
    }

    /// How much `word` says for `other` against the keyboard's own language: above zero the
    /// other's, below the keyboard's own, zero when neither model has it or both have it
    /// about as often.
    static func lean(of word: String, own: TypingDecoderModel, other: TypingDecoderModel) -> Double {
        let lower = word.lowercased()
        let mine = own.index(of: lower).map(own.unigramCost)
        let theirs = other.index(of: lower).map(other.unigramCost)
        guard mine != nil || theirs != nil else { return 0 }
        let delta = (mine ?? absentCost) - (theirs ?? absentCost)
        return min(wordClamp, max(-wordClamp, delta))
    }

    /// Which language the words before the cursor are in, one lean for each of `others`:
    /// above zero that language's, below the keyboard's own. Nil when there is no word to
    /// go on.
    static func leans(before: String, own: TypingDecoderModel, others: [TypingDecoderModel]) -> [Double]? {
        let words = before.suffix(160).split(whereSeparator: { !$0.isLetter && $0 != "'" }).suffix(contextWords)
        guard !words.isEmpty else { return nil }
        return others.map { other in
            var total = 0.0
            var weight = 1.0
            for word in words.reversed() {
                total += weight * lean(of: String(word), own: own, other: other)
                weight *= decay
            }
            return clamped(total)
        }
    }

    /// The leans a swipe is read with: the words before it, nudged by what was swiped before,
    /// or with no words there, most of that.
    static func resolved(context: [Double]?, carried: [Double]) -> [Double] {
        guard let context else { return carried.map { $0 * carryShare } }
        return context.indices.map { clamped(context[$0] + 0.25 * (carried.indices.contains($0) ? carried[$0] : 0)) }
    }

    /// What is carried on once `word` went in at `leans`.
    static func carried(
        after word: String, leans: [Double], own: TypingDecoderModel, others: [TypingDecoderModel]
    ) -> [Double] {
        others.indices.map { index in
            clamped(decay * (leans.indices.contains(index) ? leans[index] : 0) + lean(of: word, own: own, other: others[index]))
        }
    }

    /// Nats (before `lmWeight`) a reading pays in each language at `leans`, the keyboard's
    /// own first: -ln of each language's share of a softmax over the leans, the keyboard's
    /// own counted at its head start, capped. With one other language that is the logistic
    /// in its lean less the head start.
    static func penalties(leans: [Double]) -> [Double] {
        let scores = [ownBias] + leans
        let top = scores.max() ?? 0
        let total = top + log(scores.reduce(0) { $0 + exp($1 - top) })
        return scores.map { min(maxPenalty, total - $0) }
    }

    /// Every language's readings as one list, best first: `own` the keyboard's own
    /// language's, `others[k - 1]` language k's. Each list's language cost is put on the same
    /// weight first (a decoder weighs a word after one its model knows more than a word after
    /// one it doesn't, which would favour the language that doesn't know the word before),
    /// then pays its language's penalty. Texts are compared lowercased; of a word several
    /// read, the cheapest stays.
    static func merge(
        own: [SwipeDecoder.Candidate],
        others: [[SwipeDecoder.Candidate]],
        leans: [Double],
        limit: Int
    ) -> [Reading] {
        guard others.contains(where: { !$0.isEmpty }) else {
            return own.prefix(limit).map { Reading(candidate: $0, language: 0) }
        }
        let lists = [own] + others
        let weight = lists.compactMap { $0.first?.lmWeight }.max() ?? 0
        // A language with no lean given is read as the words before it said nothing.
        let penalty = penalties(leans: others.indices.map { leans.indices.contains($0) ? leans[$0] : 0 })
        var best: [String: Int] = [:]
        var merged: [Reading] = []
        merged.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        for (language, list) in lists.enumerated() {
            for item in list {
                var candidate = item
                candidate.cost += (weight - item.lmWeight) * item.lm + weight * penalty[language]
                candidate.lmWeight = weight
                let key = candidate.text.lowercased()
                if let at = best[key] {
                    // Your own word or spelling stays the keyboard's reading of it.
                    if candidate.cost < merged[at].candidate.cost, !merged[at].candidate.isOwnWord {
                        merged[at] = Reading(candidate: candidate, language: language)
                    }
                } else {
                    best[key] = merged.count
                    merged.append(Reading(candidate: candidate, language: language))
                }
            }
        }
        return Array(
            merged.enumerated()
                .sorted { $0.element.candidate.cost != $1.element.candidate.cost
                    ? $0.element.candidate.cost < $1.element.candidate.cost : $0.offset < $1.offset }
                .map(\.element)
                .prefix(limit)
        )
    }

    private static func clamped(_ lean: Double) -> Double {
        min(leanClamp, max(-leanClamp, lean))
    }
}
