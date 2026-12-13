import Foundation

/// ElevenLabs' Scribe v3 Live, the streaming model: audio goes up in small pieces over a
/// WebSocket and the words so far come back as they are heard
/// (https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime).
/// Measured against the service (`ios/docs/verification.md`, Remote transcription): each
/// `partial_transcript` holds every word since the last pause, a pause of 1.5 s ends the
/// stretch with a `committed_transcript`, and the next partial starts again from nothing.
nonisolated enum ElevenLabsScribeLive {
    static let endpoint = "wss://api.elevenlabs.io/v1/speech-to-text/realtime"
    static let model = "scribe_v3_live"
    /// The rate the audio is sent at, 16-bit mono.
    static let sampleRate = 16_000

    enum Event: Equatable {
        case started
        /// The words since the last pause, which the next message may still change.
        case partial(String)
        /// A stretch the service won't change again.
        case committed(String)
        /// The service ended the session; its message type says why.
        case failed(String)
        case other
    }

    /// Message types after which no more words come.
    static let fatal: Set<String> = [
        "error", "auth_error", "quota_exceeded", "unaccepted_terms", "rate_limited", "queue_overflow",
        "resource_exhausted", "session_time_limit_exceeded", "input_error", "chunk_size_exceeded",
        "transcriber_error",
    ]

    /// `languages` are ISO 639 codes, the dictation's own first; the service splits the
    /// speech at pauses itself (`vad`).
    static func url(languages: [String]) -> URL? {
        var components = URLComponents(string: endpoint)
        var query = [
            URLQueryItem(name: "model_id", value: model),
            URLQueryItem(name: "audio_format", value: "pcm_\(sampleRate)"),
            URLQueryItem(name: "commit_strategy", value: "vad"),
        ]
        if let first = languages.first {
            query.append(URLQueryItem(name: "language_code", value: first))
            query += languages.dropFirst().map { URLQueryItem(name: "secondary_languages", value: $0) }
        }
        components?.queryItems = query
        return components?.url
    }

    static func request(languages: [String], apiKey: String) -> URLRequest? {
        guard let url = url(languages: languages) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.timeoutInterval = 10
        return request
    }

    /// One piece of 16 kHz 16-bit mono audio as the service takes it.
    static func audioMessage(_ pcm: Data) -> String {
        "{\"message_type\":\"input_audio_chunk\",\"audio_base_64\":\"\(pcm.base64EncodedString())\",\"commit\":false,\"sample_rate\":\(sampleRate)}"
    }

    static func event(from message: String) -> Event {
        struct Message: Decodable {
            let message_type: String
            let text: String?
        }
        guard let message = try? JSONDecoder().decode(Message.self, from: Data(message.utf8)) else { return .other }
        switch message.message_type {
        case "session_started": return .started
        case "partial_transcript": return .partial(message.text ?? "")
        case "committed_transcript", "committed_transcript_with_timestamps": return .committed(message.text ?? "")
        case let type where fatal.contains(type): return .failed(type)
        default: return .other
        }
    }

    /// The stretches the service settled and the one it is still hearing as the words on
    /// screen: a settled stretch stays, and the open one's last words show as the tentative
    /// tail, since the next message may change them. The quotation marks the service puts
    /// round words of another language are taken off, as they are from the upload's
    /// transcript (`BorrowedWordQuotes`; `languages` as the session was opened with).
    static func transcript(
        committed: [String], partial: String, languages: [String] = [], words: LanguageWords = .bundled
    ) -> LiveTranscript {
        let clean = { BorrowedWordQuotes.removed(from: $0, languages: languages, words: words) }
        let open = ParakeetLiveWords.transcript(clean(partial))
        let settled = (committed.map(clean) + [open.settled])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return LiveTranscript(settled: settled, tentative: open.tentative)
    }
}

/// Live words from Scribe v3 Live while the keyboard records (Labs › Remote transcription):
/// the capture's chunks are resampled to 16 kHz and sent as they arrive, and each message
/// back replaces the words on screen. Only for the preview, as the keyboard's other live
/// sources: the dictation's own text still comes from the recording once it stops
/// (`RemoteTranscription.attempt`). Whatever goes wrong (no connection, a refused key, a
/// session the service ends) it gives up and the keyboard records as without live words.
@MainActor
final class ElevenLabsLiveTranscriber: LiveTranscriptSource {
    var onUpdate: ((LiveTranscript) -> Void)?
    var onFailure: ((String) -> Void)?

    private let resampler: StreamingAudioResampler
    private let socket: URLSessionWebSocketTask
    private let languages: [String]
    private let log: (String) -> Void
    /// 16 kHz audio not sent yet: everything before the session starts, then less than a piece.
    private var pending = Data()
    private var committed: [String] = []
    private var started = false
    private var stopped = false
    private var messages = 0
    private let createdAt = Date()

    /// A tenth of a second of audio a message: small enough for words to follow the voice,
    /// large enough that a dictation isn't thousands of messages.
    static let pieceBytes = ElevenLabsScribeLive.sampleRate / 10 * 2
    /// Audio held while the session starts; past this it gives up (`onFailure`).
    static let maximumPendingSeconds: Double = 4

    init?(
        sampleRate: Double,
        languages: [String],
        apiKey: String,
        session: URLSession = RemoteTranscription.session,
        log: @escaping (String) -> Void
    ) {
        guard let request = ElevenLabsScribeLive.request(languages: languages, apiKey: apiKey),
              let resampler = try? StreamingAudioResampler(
                  inputSampleRate: sampleRate,
                  outputSampleRate: Double(ElevenLabsScribeLive.sampleRate)
              ) else { return nil }
        self.resampler = resampler
        self.languages = languages
        self.log = log
        socket = session.webSocketTask(with: request)
        socket.resume()
        listen()
    }

    func append(_ pcm: Data) {
        guard !stopped, !pcm.isEmpty else { return }
        do {
            try resampler.append(pcm16: pcm) { chunk in
                pending.append(chunk)
            }
        } catch {
            fail("resampling failed: \(error)")
            return
        }
        guard started else {
            let held = Double(pending.count / 2) / Double(ElevenLabsScribeLive.sampleRate)
            if held > Self.maximumPendingSeconds {
                fail("no session after \(Int(Self.maximumPendingSeconds)) s of audio")
            }
            return
        }
        sendPending()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        onUpdate = nil
        pending = Data()
        socket.cancel(with: .normalClosure, reason: nil)
        log("live: remote stopped after \(messages) messages")
    }

    /// Everything held goes when the session starts; after that, whole pieces as they fill.
    /// What is left over is copied into a buffer of its own, so the audio already sent is
    /// let go of rather than kept behind a slice for the length of the dictation.
    private func sendPending() {
        var offset = pending.startIndex
        while pending.endIndex - offset >= Self.pieceBytes {
            let piece = pending.subdata(in: offset..<(offset + Self.pieceBytes))
            offset += Self.pieceBytes
            socket.send(.string(ElevenLabsScribeLive.audioMessage(piece))) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in self?.fail("send failed: \(Self.reason(error))") }
            }
        }
        if offset > pending.startIndex {
            pending = pending.subdata(in: offset..<pending.endIndex)
        }
    }

    private func listen() {
        socket.receive { [weak self] result in
            Task { @MainActor in self?.received(result) }
        }
    }

    private func received(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
        guard !stopped else { return }
        switch result {
        case .failure(let error):
            fail("connection ended: \(Self.reason(error))")
            return
        case .success(.string(let message)):
            handle(ElevenLabsScribeLive.event(from: message))
        case .success:
            break
        }
        if !stopped { listen() }
    }

    private func handle(_ event: ElevenLabsScribeLive.Event) {
        switch event {
        case .started:
            started = true
            log(String(format: "live: remote session after %.2f s", Date().timeIntervalSince(createdAt)))
            sendPending()
        case .partial(let text):
            messages += 1
            onUpdate?(ElevenLabsScribeLive.transcript(committed: committed, partial: text, languages: languages))
        case .committed(let text):
            messages += 1
            committed.append(text)
            onUpdate?(ElevenLabsScribeLive.transcript(committed: committed, partial: "", languages: languages))
        case .failed(let type):
            fail("service said \(type)")
        case .other:
            break
        }
    }

    private func fail(_ reason: String) {
        guard !stopped else { return }
        log("live: remote gave up: \(reason)")
        let failure = onFailure
        stop()
        failure?(reason)
    }

    /// An error's domain and code, never its text: a URL error's description can carry the
    /// address, and nothing about a request belongs in the log.
    nonisolated private static func reason(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
