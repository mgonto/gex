import Foundation

/// ElevenLabs' Scribe v3 for a finished recording: one upload, one transcript back
/// (`POST /v1/speech-to-text`, https://elevenlabs.io/docs/api-reference/speech-to-text/convert).
/// What goes up is the recording, the languages to expect, the recognition hints as keyterms
/// and whether to leave out filler words. Nothing else about the dictation, the field or the
/// iPhone. Measured against the service (`ios/docs/verification.md`, Remote transcription):
/// - `secondary_language_codes` without `language_code` is refused, so the first language is
///   always sent as `language_code`.
/// - The answer's `language_code` repeats the one sent, whatever was spoken, so the language
///   of the transcript is read from its words (`RemoteTranscriptionLanguages.identifier(of:)`).
/// - A word in another language than the sentence's comes back between quotation marks, and
///   no parameter turns that off, so the caller takes them off (`BorrowedWordQuotes`).
nonisolated enum ElevenLabsScribe {
    static let endpoint = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!
    static let model = "scribe_v3"
    /// Past 100 keyterms a request is billed for at least 20 seconds; dictation's hints stop
    /// at 100 already (`CustomVocabularySettings.maxTermCount`).
    static let maxKeyterms = 100
    static let maxKeytermLength = 50
    static let maxKeytermWords = 5
    /// Characters the service refuses in a keyterm.
    static let refusedKeytermCharacters = CharacterSet(charactersIn: "<>{}[]\\")

    struct Options: Equatable, Sendable {
        /// ISO 639 codes, the dictation's own language first.
        var languages: [String]
        var keyterms: [String] = []
        /// Leaves out filler words and false starts (`no_verbatim`).
        var dropsFillers = false
    }

    /// A recording as the request sends it: raw 16 kHz mono 16-bit samples where the file
    /// holds exactly that (both of Hex's captures do), which the service reads fastest, else
    /// the file as it is.
    enum Audio: Equatable, Sendable {
        case pcm16kMono(Data)
        case file(Data, name: String)

        var count: Int {
            switch self {
            case .pcm16kMono(let data), .file(let data, _): data.count
            }
        }
    }

    enum Failure: Error, Equatable {
        case refused(status: Int)
        case unreadableAnswer
    }

    static func audio(from file: Data, name: String) -> Audio {
        if let samples = WAVFile.pcm16kMono(in: file) { return .pcm16kMono(samples) }
        return .file(file, name: name)
    }

    /// The hints the service accepts as keyterms, in their order: at most 50 characters and
    /// five words each, without the characters it refuses, and no more than 100.
    static func keyterms(from hints: [String]) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for hint in hints {
            let term = hint.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !term.isEmpty, term.count <= maxKeytermLength,
                  term.split(separator: " ").count <= maxKeytermWords,
                  term.rangeOfCharacter(from: refusedKeytermCharacters) == nil,
                  seen.insert(term.lowercased()).inserted else { continue }
            terms.append(term)
            if terms.count == maxKeyterms { break }
        }
        return terms
    }

    static func request(audio: Audio, options: Options, apiKey: String, boundary: String = UUID().uuidString) -> URLRequest {
        var form = MultipartForm(boundary: boundary, audioBytes: audio.count)
        form.add("model_id", model)
        if let first = options.languages.first {
            form.add("language_code", first)
            options.languages.dropFirst().forEach { form.add("secondary_language_codes", $0) }
        }
        // A dictation is one speaker's words: no "(laughter)", no speakers, no timings.
        form.add("tag_audio_events", "false")
        form.add("timestamps_granularity", "none")
        if options.dropsFillers { form.add("no_verbatim", "true") }
        keyterms(from: options.keyterms).forEach { form.add("keyterms", $0) }
        switch audio {
        case .pcm16kMono(let samples):
            form.add("file_format", "pcm_s16le_16")
            form.addFile("file", name: "audio.pcm", type: "application/octet-stream", data: samples)
        case .file(let data, let name):
            form.addFile("file", name: name, type: "application/octet-stream", data: data)
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = form.finish()
        return request
    }

    /// The transcript in the service's answer, trimmed; empty when it heard no words.
    static func text(status: Int, body: Data) throws -> String {
        guard (200..<300).contains(status) else { throw Failure.refused(status: status) }
        struct Answer: Decodable { let text: String }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: body) else { throw Failure.unreadableAnswer }
        return answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A `multipart/form-data` body, built in memory with the audio copied into it once.
nonisolated struct MultipartForm {
    let boundary: String
    private var body = Data()

    init(boundary: String, audioBytes: Int = 0) {
        self.boundary = boundary
        // Room for the audio and the fields around it (a hundred keyterms are about 10 KB),
        // so the body is never grown and copied while the audio is in it.
        body.reserveCapacity(audioBytes + 16_384)
    }

    mutating func add(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func addFile(_ field: String, name: String, type: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(name)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    /// Closes the body and hands it over. Once: nothing is added after it.
    mutating func finish() -> Data {
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }
}

/// Reads a RIFF/WAVE file's chunks. A recorder may put other chunks before the samples, so
/// the samples are found by walking them, never at a fixed offset.
nonisolated enum WAVFile {
    /// The file's samples when it is 16 kHz, mono, 16-bit linear PCM; nil for anything else.
    /// They are a slice of `file`, sharing its bytes: its indices are the file's, not from
    /// zero, so read it by its own `startIndex` or append it whole.
    static func pcm16kMono(in file: Data) -> Data? {
        guard file.count >= 12, tag(file, 0) == "RIFF", tag(file, 8) == "WAVE" else { return nil }
        var offset = 12
        var isWanted = false
        while offset + 8 <= file.count {
            let id = tag(file, offset)
            let size = Int(uint32(file, offset + 4))
            let start = offset + 8
            if id == "fmt " {
                guard size >= 16, start + 16 <= file.count else { return nil }
                let format = uint16(file, start)
                let channels = uint16(file, start + 2)
                let rate = uint32(file, start + 4)
                let bits = uint16(file, start + 14)
                isWanted = format == 1 && channels == 1 && rate == 16_000 && bits == 16
            } else if id == "data" {
                guard isWanted else { return nil }
                // A recording cut short can claim more samples than it holds.
                let end = min(file.count, start + size)
                let length = (end - start) & ~1
                guard length > 0 else { return nil }
                // A slice, not a copy: the recording is mapped from its file, and a keyboard
                // has little memory to hold it twice.
                return file[(file.startIndex + start)..<(file.startIndex + start + length)]
            }
            // Chunks are padded to an even size.
            offset = start + size + (size & 1)
        }
        return nil
    }

    private static func tag(_ data: Data, _ offset: Int) -> String {
        String(decoding: data[(data.startIndex + offset)..<(data.startIndex + offset + 4)], as: UTF8.self)
    }

    private static func uint16(_ data: Data, _ offset: Int) -> UInt16 {
        let at = data.startIndex + offset
        return UInt16(data[at]) | UInt16(data[at + 1]) << 8
    }

    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        let at = data.startIndex + offset
        return UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }
}
