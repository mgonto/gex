import Foundation
import NaturalLanguage

/// The languages a remote service is told to expect in a dictation: the dictation's own
/// language first, then the language of every other keyboard turned on in Hex, one entry per
/// language. Someone who types in English and Spanish speaks English, Spanish or both in one
/// dictation, and the service reads each without a switch.
nonisolated struct RemoteTranscriptionLanguages: Equatable, Sendable {
    /// BCP 47 identifiers (`es-AR`, `en-US`), the dictation's own language first.
    let identifiers: [String]

    init(identifiers: [String]) {
        var seen = Set<String>()
        self.identifiers = identifiers.filter { identifier in
            guard let code = Self.code(of: identifier) else { return false }
            return seen.insert(code).inserted
        }
    }

    /// For a dictation in `dictation` (BCP 47), or in the language dictation uses when nil.
    static func current(
        dictation: String? = nil,
        settings: LanguageSettings = LanguageSettings()
    ) -> RemoteTranscriptionLanguages {
        let own = dictation ?? settings.effectiveDictationLanguage ?? settings.wantedDictationLanguage() ?? "en-US"
        let keyboards = settings.keyboardLanguages.map { settings.dictationLanguage(for: $0) ?? $0.rawValue }
        return RemoteTranscriptionLanguages(identifiers: [own] + keyboards)
    }

    /// The languages as the service takes them (ISO 639: `es`, `en`).
    var codes: [String] {
        identifiers.compactMap(Self.code(of:))
    }

    /// Which of the languages `text` is written in, as its identifier here: the pipeline that
    /// formats a transcript runs in the language it came out in, and the service doesn't say
    /// which that was. Apple's language recogniser reads the words, choosing only among these
    /// languages; a text too short or too mixed to tell is the dictation's own language.
    func identifier(of text: String) -> String? {
        guard identifiers.count > 1 else { return identifiers.first }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = codes.map(NLLanguage.init(rawValue:))
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage,
              let confidence = recognizer.languageHypotheses(withMaximum: 1)[dominant],
              confidence >= Self.confidenceNeeded else { return identifiers.first }
        return identifiers.first { Self.code(of: $0) == dominant.rawValue } ?? identifiers.first
    }

    /// Below this the recogniser's pick is a guess between two languages.
    static let confidenceNeeded = 0.6

    private static func code(of identifier: String) -> String? {
        Locale(identifier: identifier).language.languageCode?.identifier
    }
}
