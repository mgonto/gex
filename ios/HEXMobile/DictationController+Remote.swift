import Foundation
import os

extension DictationController {
    /// What a capture's recording says, and who heard it.
    struct CaptureTranscript: Sendable {
        let text: String
        /// The language the words came out in (BCP 47) when a remote service wrote them; nil
        /// for the iPhone's own transcriber, which says its own.
        let language: String?
        /// The remote service's name when it wrote the text; nil for the iPhone's model.
        let engineName: String?
    }

    private nonisolated static let remoteLog = Logger(subsystem: "anomaly.hex.mobile", category: "remote")

    /// A finished capture's words: from Labs › Remote transcription's service while it is on
    /// with a key (`RemoteTranscription.attempt`), else from `transcriber`, the model on the
    /// iPhone, exactly as without the switch. The service gets the hints the model gets, the
    /// dictation's language with the other keyboards' languages, and leaves out filler words
    /// where Clean up what I say would.
    static func transcribeCapture(
        _ url: URL,
        seconds: Double,
        preferences: DictationPipeline.Preferences,
        language: String,
        with transcriber: any LocalTranscribing
    ) async throws -> CaptureTranscript {
        let hints = preferences.recognitionHints
        if let heard = try await RemoteTranscription.attempt(
            url,
            hints: hints,
            dropsFillers: preferences.remoteDropsFillers,
            audioSeconds: seconds,
            languages: .current(dictation: language),
            log: { remoteLog.info("\($0, privacy: .public)") }
        ) {
            return CaptureTranscript(text: heard.text, language: heard.language, engineName: heard.vendor.displayName)
        }
        let text = try await transcriber.transcribe(url, vocabulary: hints)
        return CaptureTranscript(text: text, language: nil, engineName: nil)
    }
}
