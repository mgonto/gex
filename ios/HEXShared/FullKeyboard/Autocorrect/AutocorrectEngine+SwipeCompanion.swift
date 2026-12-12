import UIKit

/// Settings › Labs › Swipe in all languages: a swipe is read in every chosen language that
/// swipes, and each reading is cased and filtered by its own language's rules. Bilingual
/// autocorrect's second language (`partner`) has an engine already; any further language
/// gets a companion from here.
extension AutocorrectEngine {
    /// An engine with `other`'s dictionary, spellings and never-offer list, for the swipe
    /// readings in that language (`SwipeTyping.rules(for:)`): what `modelSpelling(of:)`,
    /// `withoutStrayCapital`, `mayOffer` and the dictionary's capitals answer there. It reads
    /// your words from this engine's list, and neither learns nor corrects anything: taps are
    /// still autocorrected in this engine's language and its partner's.
    func swipeCompanion(
        for other: KeyboardLanguage, available: [String] = UITextChecker.availableLanguages
    ) -> AutocorrectEngine {
        let companion = AutocorrectEngine(checker: SystemTextChecker(), learnedWords: learnedWords)
        companion.setLanguage(other, available: available)
        shareSwipeRules(with: companion)
        return companion
    }

    /// Keeps a companion's settings as this engine's (Suggest swear words,
    /// Auto-capitalization), whenever the swipe's word lists are synced.
    func shareSwipeRules(with companion: AutocorrectEngine) {
        if companion.allowsSwearing != allowsSwearing { companion.allowsSwearing = allowsSwearing }
        if companion.addsCapitals != addsCapitals { companion.addsCapitals = addsCapitals }
    }
}
