import XCTest
@testable import HEX

/// Labs › Remote transcription: a dictation's recording goes to the picked service only while
/// the switch is on with a key, and every failure leaves the iPhone's own model to transcribe.
@MainActor
final class RemoteTranscriptionTests: XCTestCase {
    private final class MemoryKeys: RemoteTranscriptionKeyStoring, @unchecked Sendable {
        var keys: [RemoteTranscriptionVendor: String] = [:]

        func key(for vendor: RemoteTranscriptionVendor) -> String? { keys[vendor] }

        func setKey(_ key: String?, for vendor: RemoteTranscriptionVendor) throws {
            keys[vendor] = (key?.isEmpty ?? true) ? nil : key
        }
    }

    /// What a transport saw and what it answers.
    private final class Service: @unchecked Sendable {
        var requests: [URLRequest] = []
        var answer: Result<(Int, String), Error> = .success((200, #"{"text":"Hola, ¿cómo andás? Mañana nos vemos en la oficina."}"#))
        var delay: Double = 0

        var transport: RemoteTranscription.Transport {
            { [self] request in
                requests.append(request)
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                let (status, body) = try answer.get()
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), response)
            }
        }
    }

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var keys: MemoryKeys!
    private var recording: URL!

    override func setUp() async throws {
        suiteName = "RemoteTranscriptionTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        keys = MemoryKeys()
        recording = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName!).wav")
        try Self.wav(rate: 16_000, channels: 1, samples: 1_600).write(to: recording)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: recording)
    }

    private var settings: RemoteTranscriptionSettings {
        RemoteTranscriptionSettings(defaults: defaults, keys: keys)
    }

    private let spanishFirst = RemoteTranscriptionLanguages(identifiers: ["es-AR", "en-US"])
    private let englishFirst = RemoteTranscriptionLanguages(identifiers: ["en-US", "es-AR"])

    /// A RIFF/WAVE file of silence, with `extra` bytes in a chunk of their own before the samples.
    private static func wav(rate: UInt32, channels: UInt16, samples: Int, bits: UInt16 = 16, extra: Int = 0) -> Data {
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let dataBytes = samples * Int(channels) * Int(bits / 8)
        var body = Data("WAVE".utf8)
        body += Data("fmt ".utf8) + le(UInt32(16)) + le(UInt16(1)) + le(channels) + le(rate)
        body += le(rate * UInt32(channels) * UInt32(bits / 8)) + le(channels * (bits / 8)) + le(bits)
        if extra > 0 {
            body += Data("FLLR".utf8) + le(UInt32(extra)) + Data(count: extra + (extra & 1))
        }
        body += Data("data".utf8) + le(UInt32(dataBytes)) + Data(count: dataBytes)
        return Data("RIFF".utf8) + le(UInt32(body.count)) + body
    }

    private func form(_ request: URLRequest) -> String {
        String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    }

    private func field(_ name: String, _ value: String) -> String {
        "name=\"\(name)\"\r\n\r\n\(value)\r\n"
    }

    // MARK: - The switch

    func testOffByDefaultAndNothingIsSentWithoutTheSwitchOrAKey() async throws {
        let service = Service()
        XCTAssertFalse(settings.isEnabled)
        XCTAssertNil(settings.active)

        // A key alone sends nothing.
        try settings.saveKey("key-1")
        XCTAssertNil(settings.active)
        var heard = try await RemoteTranscription.attempt(
            recording, hints: [], audioSeconds: 1,
            languages: self.spanishFirst, settings: settings, transport: service.transport
        )
        XCTAssertNil(heard)

        // The switch alone sends nothing either.
        try settings.removeKey()
        settings.isEnabled = true
        XCTAssertNil(settings.active)
        heard = try await RemoteTranscription.attempt(
            recording, hints: [], audioSeconds: 1,
            languages: self.spanishFirst, settings: settings, transport: service.transport
        )
        XCTAssertNil(heard)
        XCTAssertTrue(service.requests.isEmpty)

        try settings.saveKey("  key-1\n")
        XCTAssertEqual(settings.active, RemoteTranscriptionPlan(vendor: .elevenLabsScribeV3, apiKey: "key-1"))
    }

    func testTheServicePickedIsKeptAndAnUnknownOneFallsBackToTheFirst() {
        XCTAssertEqual(settings.vendor, .elevenLabsScribeV3)
        settings.vendor = .elevenLabsScribeV3
        XCTAssertEqual(defaults.string(forKey: RemoteTranscriptionSettings.vendorKey), "elevenlabs.scribe-v3")
        defaults.set("a-service-since-removed", forKey: RemoteTranscriptionSettings.vendorKey)
        XCTAssertEqual(settings.vendor, RemoteTranscriptionVendor.allCases[0])
    }

    // MARK: - What goes to the service

    func testTheRequestCarriesTheRecordingTheLanguagesAndTheHints() async throws {
        settings.isEnabled = true
        try settings.saveKey("key-1")
        let service = Service()
        let heard = try await RemoteTranscription.attempt(
            recording, hints: ["brindlewick", "Río de la Plata"], audioSeconds: 1,
            languages: self.englishFirst, settings: settings, transport: service.transport
        )

        let request = try XCTUnwrap(service.requests.first)
        XCTAssertEqual(request.url, ElevenLabsScribe.endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "key-1")
        let body = form(request)
        XCTAssertTrue(body.contains(field("model_id", "scribe_v3")))
        // The dictation's own language, then the other keyboards'.
        XCTAssertTrue(body.contains(field("language_code", "en")))
        XCTAssertTrue(body.contains(field("secondary_language_codes", "es")))
        XCTAssertTrue(body.contains(field("keyterms", "brindlewick")))
        XCTAssertTrue(body.contains(field("keyterms", "Río de la Plata")))
        // Filler words stay unless the caller asks for them to go.
        XCTAssertFalse(body.contains("no_verbatim"))
        XCTAssertTrue(body.contains(field("tag_audio_events", "false")))
        XCTAssertTrue(body.contains(field("timestamps_granularity", "none")))
        // Hex's own 16 kHz recording goes as the raw samples, without the file's header.
        XCTAssertTrue(body.contains(field("file_format", "pcm_s16le_16")))
        XCTAssertFalse(body.contains("RIFF"))

        // The words were Spanish, though English was the dictation's language.
        XCTAssertEqual(heard?.language, "es-AR")
        XCTAssertEqual(heard?.text, "Hola, ¿cómo andás? Mañana nos vemos en la oficina.")
        XCTAssertEqual(heard?.vendor, .elevenLabsScribeV3)
    }

    func testFillerWordsStayUnlessAskedAndOneLanguageSendsNoSecond() {
        let asked = ElevenLabsScribe.request(
            audio: .pcm16kMono(Data(count: 320)),
            options: ElevenLabsScribe.Options(languages: ["es"], dropsFillers: true),
            apiKey: "key-1",
            boundary: "b"
        )
        XCTAssertTrue(form(asked).contains(field("no_verbatim", "true")))

        let request = ElevenLabsScribe.request(
            audio: .pcm16kMono(Data(count: 320)),
            options: ElevenLabsScribe.Options(languages: ["es"]),
            apiKey: "key-1",
            boundary: "b"
        )
        let body = form(request)
        XCTAssertTrue(body.contains(field("language_code", "es")))
        XCTAssertFalse(body.contains("secondary_language_codes"))
        XCTAssertFalse(body.contains("no_verbatim"))
        XCTAssertFalse(body.contains("keyterms"))
        XCTAssertTrue(body.hasSuffix("--b--\r\n"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=b")
    }

    func testFillersAreDroppedOnlyWhereCleanUpWhatISayWould() async throws {
        var preferences = DictationPipeline.Preferences(style: .casual)
        XCTAssertTrue(preferences.remoteDropsFillers)
        preferences.cleanupTagger = false
        XCTAssertFalse(preferences.remoteDropsFillers)
        preferences.cleanupTagger = true
        preferences.style = .verbatim
        XCTAssertFalse(preferences.remoteDropsFillers)

        // What that decides is what the service is asked.
        settings.isEnabled = true
        try settings.saveKey("key-1")
        let service = Service()
        for dropsFillers in [true, false] {
            _ = try await RemoteTranscription.attempt(
                recording, hints: [], dropsFillers: dropsFillers, audioSeconds: 1,
                languages: self.spanishFirst, settings: settings, transport: service.transport
            )
        }
        XCTAssertEqual(service.requests.count, 2)
        XCTAssertTrue(form(service.requests[0]).contains(field("no_verbatim", "true")))
        XCTAssertFalse(form(service.requests[1]).contains("no_verbatim"))
    }

    func testKeytermsAreTheHintsTheServiceAccepts() {
        let long = String(repeating: "a", count: 51)
        let terms = ElevenLabsScribe.keyterms(from: [
            "brindlewick", "  Río   de la\tPlata ", "Brindlewick", long, "one two three four five six",
            "a<b", "curly{brace}", "back\\slash", "", "five words are still fine",
        ])
        XCTAssertEqual(terms, ["brindlewick", "Río de la Plata", "five words are still fine"])

        let many = (0..<150).map { "word\($0)" }
        XCTAssertEqual(ElevenLabsScribe.keyterms(from: many), Array(many.prefix(100)))
    }

    func testAWavFileIsReadByItsChunks() {
        let plain = Self.wav(rate: 16_000, channels: 1, samples: 100)
        XCTAssertEqual(WAVFile.pcm16kMono(in: plain)?.count, 200)
        // A recorder's padding chunk before the samples.
        let padded = Self.wav(rate: 16_000, channels: 1, samples: 100, extra: 4_043)
        XCTAssertEqual(WAVFile.pcm16kMono(in: padded)?.count, 200)
        // A recording cut short claims more than it holds: what is there is read, in whole samples.
        XCTAssertEqual(WAVFile.pcm16kMono(in: plain.dropLast(51))?.count, 148)
        // The samples are the file's own bytes, and a file that is itself a slice reads the same.
        let samples = WAVFile.pcm16kMono(in: padded)
        XCTAssertEqual(samples?.startIndex, padded.count - 200)
        XCTAssertEqual(WAVFile.pcm16kMono(in: (Data(count: 7) + padded).dropFirst(7))?.count, 200)

        XCTAssertNil(WAVFile.pcm16kMono(in: Self.wav(rate: 48_000, channels: 1, samples: 100)))
        XCTAssertNil(WAVFile.pcm16kMono(in: Self.wav(rate: 16_000, channels: 2, samples: 100)))
        XCTAssertNil(WAVFile.pcm16kMono(in: Self.wav(rate: 16_000, channels: 1, samples: 100, bits: 8)))
        XCTAssertNil(WAVFile.pcm16kMono(in: Data("not a recording".utf8)))
        XCTAssertNil(WAVFile.pcm16kMono(in: Data()))

        // Anything else goes up as the file it is.
        let other = Self.wav(rate: 48_000, channels: 1, samples: 100)
        XCTAssertEqual(ElevenLabsScribe.audio(from: other, name: "a.wav"), .file(other, name: "a.wav"))
        let body = form(ElevenLabsScribe.request(
            audio: .file(other, name: "a.wav"), options: ElevenLabsScribe.Options(languages: ["en"]), apiKey: "k"
        ))
        XCTAssertFalse(body.contains("file_format"))
        XCTAssertTrue(body.contains("filename=\"a.wav\""))
    }

    /// Every Spanish and English sentence here is one the service wrote for a recording of
    /// it, and the words are looked up in the keyboard's own lists, as on the iPhone.
    func testQuotesRoundWordsOfAnotherLanguageAreTakenOff() throws {
        let clean = { BorrowedWordQuotes.removed(from: $0, languages: ["es-AR", "en-US"]) }
        XCTAssertEqual(
            clean(#"Te mando el "link" del "meeting" por "mail" y después hacemos un "call" para ver el "roadmap"."#),
            "Te mando el link del meeting por mail y después hacemos un call para ver el roadmap."
        )
        XCTAssertEqual(
            clean(#"Te escribo por Slack y después subimos el "pull request" a GitHub para el "code review"."#),
            "Te escribo por Slack y después subimos el pull request a GitHub para el code review."
        )
        XCTAssertEqual(
            clean(#"Deploy mañana a la mañana. El "feature flag" queda apagado, así que no hay "breaking changes"."#),
            "Deploy mañana a la mañana. El feature flag queda apagado, así que no hay breaking changes."
        )
        // A word both languages have goes by where it is more usual.
        XCTAssertEqual(clean(#"Instalé el "software" y miramos el "show"."#), "Instalé el software y miramos el show.")
        // Typographic marks are the same marks.
        XCTAssertEqual(clean("Hacemos el «deploy» y el “release” mañana."), "Hacemos el deploy y el release mañana.")
        // The other way round: Spanish words in an English sentence.
        XCTAssertEqual(
            clean(#"Tomorrow we are having an "asado" with the "jefe" at his house."#),
            "Tomorrow we are having an asado with the jefe at his house."
        )
        // Each sentence is read in its own language.
        XCTAssertEqual(
            clean(#"Mañana hacemos el "deploy". Then we can talk about the word "deploy" with the "jefe"."#),
            #"Mañana hacemos el deploy. Then we can talk about the word "deploy" with the jefe."#
        )

        // A word of the sentence's own language quoted to talk about it keeps its marks, and
        // so do what someone said and what something is called.
        for kept in [
            #"La palabra "che" se usa mucho en Argentina. Le dicen "el flaco"."#,
            #"The word "serendipity" is my favorite."#,
            #"Ella me dijo: "No voy a ir", y se fue."#,
            #"He said, "I'm done," and walked out. Then she asked, "Are you coming?""#,
            #"Ayer vi la película "El secreto de sus ojos" y me encantó. Después leí "Rayuela"."#,
            #"Me dijo: "See you tomorrow" y se fue."#,
            #"Dijo: "Hola" y "Chau"."#,
            "Sin comillas, nada cambia.",
            "",
        ] {
            XCTAssertEqual(clean(kept), kept)
        }
        // A mark with no partner stays: the live words stop mid-sentence.
        XCTAssertEqual(clean(#"Después hacemos un "call" para ver el "road"#), #"Después hacemos un call para ver el "road"#)

        // With nothing round it to read, a quoted word is taken as the dictation's own language.
        XCTAssertEqual(clean(#""deploy""#), "deploy")
        XCTAssertEqual(clean(#""che""#), #""che""#)
        XCTAssertEqual(BorrowedWordQuotes.removed(from: #""che""#, languages: ["en-US", "es-AR"]), "che")
    }

    /// Where the iPhone has no words for the languages, every short lower-case pair goes.
    func testWithoutWordListsShortQuotedWordsLoseTheirMarks() {
        let none = LanguageWords(has: { _ in false }, cost: { _, _ in nil })
        let clean = { BorrowedWordQuotes.removed(from: $0, languages: ["es", "en"], words: none) }
        XCTAssertEqual(clean(#"Te mando el "link" y la palabra "che"."#), "Te mando el link y la palabra che.")
        XCTAssertEqual(clean(#"Le dicen "el flaco de la esquina"."#), #"Le dicen "el flaco de la esquina"."#)
        XCTAssertEqual(clean(#"Ella me dijo: "No voy a ir", y se fue."#), #"Ella me dijo: "No voy a ir", y se fue."#)
        // A language the keyboard has no model for is such a case.
        XCTAssertEqual(
            BorrowedWordQuotes.removed(from: #"el "link""#, languages: ["xx"]), "el link"
        )
    }

    /// Both of the service's transcripts go through it, and it costs a dictation nothing
    /// it would notice: the first call maps the lists, the rest bisect them.
    func testBothTranscriptsLoseTheMarksAndFast() async throws {
        settings.isEnabled = true
        try settings.saveKey("key-1")
        let service = Service()
        let answer = try JSONSerialization.data(
            withJSONObject: ["text": #"Mañana tengo el "standup" con el equipo y la palabra "che"."#]
        )
        service.answer = .success((200, String(decoding: answer, as: UTF8.self)))
        let heard = try await RemoteTranscription.attempt(
            recording, hints: [], audioSeconds: 1, languages: self.spanishFirst, settings: settings,
            transport: service.transport
        )
        XCTAssertEqual(heard?.text, #"Mañana tengo el standup con el equipo y la palabra "che"."#)

        let live = ElevenLabsScribeLive.transcript(
            committed: [#"Te mando el "link"."#], partial: #"Después hacemos un "call" para ver el "roadmap""#,
            languages: ["es", "en"]
        )
        XCTAssertEqual(
            [live.settled, live.tentative].filter { !$0.isEmpty }.joined(separator: " "),
            "Te mando el link. Después hacemos un call para ver el roadmap"
        )

        let sentence = #"Te mando el "link" del "meeting" por "mail" y después hacemos un "call" para ver el "roadmap"."#
        let long = Array(repeating: sentence, count: 40).joined(separator: " ")
        let clock = ContinuousClock()
        let one = clock.measure {
            for _ in 0..<200 { _ = BorrowedWordQuotes.removed(from: sentence, languages: ["es", "en"]) }
        }
        let big = clock.measure {
            for _ in 0..<20 { _ = BorrowedWordQuotes.removed(from: long, languages: ["es", "en"]) }
        }
        let plain = clock.measure {
            for _ in 0..<200 { _ = BorrowedWordQuotes.removed(from: "Te mando el link del meeting.", languages: ["es", "en"]) }
        }
        // A language nothing here has asked for yet: what mapping its files costs, once.
        let load = clock.measure { _ = BundledLanguageWords.lists(for: "pt") }
        let micro = { (duration: Duration, runs: Int) in
            Double(duration.components.attoseconds) / 1e12 / Double(runs) + Double(duration.components.seconds) * 1e6 / Double(runs)
        }
        print(String(
            format: "GONTEX-BENCH-QUOTES sentence %.0f us, 40 sentences %.0f us, no quotes %.2f us, first use of a language %.0f us",
            micro(one, 200), micro(big, 20), micro(plain, 200), micro(load, 1)
        ))
        // A hundred times what it measures, so only a real regression trips it.
        XCTAssertLessThan(micro(one, 200), 20_000)
    }

    func testTheAnswerIsItsTextOrAFailure() throws {
        XCTAssertEqual(try ElevenLabsScribe.text(status: 200, body: Data(#"{"language_code":"eng","text":" Hello there. ","words":[]}"#.utf8)), "Hello there.")
        XCTAssertThrowsError(try ElevenLabsScribe.text(status: 401, body: Data(#"{"detail":{"status":"invalid_api_key"}}"#.utf8))) {
            XCTAssertEqual($0 as? ElevenLabsScribe.Failure, .refused(status: 401))
        }
        XCTAssertThrowsError(try ElevenLabsScribe.text(status: 200, body: Data("<html>".utf8))) {
            XCTAssertEqual($0 as? ElevenLabsScribe.Failure, .unreadableAnswer)
        }
    }

    // MARK: - When the service can't

    private func attempt(_ service: Service, audioSeconds: Double = 1) async throws -> RemoteTranscription.Heard? {
        try await RemoteTranscription.attempt(
            recording, hints: [], audioSeconds: audioSeconds,
            languages: self.spanishFirst, settings: settings, transport: service.transport
        )
    }

    func testEveryFailureLeavesTheDictationToTheIPhoneAndSaysWhy() async throws {
        settings.isEnabled = true
        try settings.saveKey("key-1")
        let service = Service()

        service.answer = .success((401, #"{"detail":{"status":"invalid_api_key"}}"#))
        var heard = try await attempt(service)
        XCTAssertNil(heard)
        XCTAssertEqual(settings.lastProblem, .keyRefused)

        service.answer = .failure(URLError(.notConnectedToInternet))
        heard = try await attempt(service)
        XCTAssertNil(heard)
        XCTAssertEqual(settings.lastProblem, .unreachable)

        service.answer = .failure(URLError(.timedOut))
        heard = try await attempt(service)
        XCTAssertNil(heard)
        XCTAssertEqual(settings.lastProblem, .timedOut)

        service.answer = .success((500, #"{"detail":{"status":"something_went_wrong"}}"#))
        heard = try await attempt(service)
        XCTAssertNil(heard)
        XCTAssertEqual(settings.lastProblem, .refused)

        // A dictation that comes back clears it.
        service.answer = .success((200, #"{"text":"Listo."}"#))
        heard = try await attempt(service)
        XCTAssertEqual(heard?.text, "Listo.")
        XCTAssertNil(settings.lastProblem)

        // No words heard: the iPhone's model says so in its own way, and that is no problem.
        service.answer = .success((200, #"{"text":"  "}"#))
        heard = try await attempt(service)
        XCTAssertNil(heard)
        XCTAssertNil(settings.lastProblem)
    }

    func testARecordingHexCantReadNeverReachesTheService() async throws {
        settings.isEnabled = true
        try settings.saveKey("key-1")
        try FileManager.default.removeItem(at: recording)
        let service = Service()
        let heard = try await attempt(service)
        XCTAssertNil(heard)
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertEqual(settings.lastProblem, .unreadableRecording)
    }

    func testAnAnswerThatTakesTooLongIsGivenUpOn() async throws {
        XCTAssertEqual(RemoteTranscription.deadline(audioSeconds: 8), 12)
        XCTAssertEqual(RemoteTranscription.deadline(audioSeconds: 120), 40)
        do {
            _ = try await RemoteTranscription.withDeadline(0.05) {
                try await Task.sleep(for: .seconds(5))
                return 1
            }
            XCTFail("the deadline should have passed")
        } catch {
            XCTAssertEqual(error as? RemoteTranscription.Failure, .problem(.timedOut))
        }
        let quick = try await RemoteTranscription.withDeadline(5) { 2 }
        XCTAssertEqual(quick, 2)
    }

    func testACancelledDictationIsNotAProblemAndFallsBackToNothing() async throws {
        settings.isEnabled = true
        try settings.saveKey("key-1")
        let service = Service()
        service.delay = 5
        let settings = settings
        let recording = recording!
        let languages = spanishFirst
        let task = Task {
            try await RemoteTranscription.attempt(
                recording, hints: [], audioSeconds: 1,
                languages: languages, settings: settings, transport: service.transport
            )
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled dictation should throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(settings.lastProblem)
    }

    // MARK: - Languages

    func testLanguagesAreTheDictationsOwnThenTheOtherKeyboards() {
        let languages = LanguageSettings(defaults: defaults)
        languages.keyboardLanguages = [.english, .spanish]
        let spanish = RemoteTranscriptionLanguages.current(dictation: "es-AR", settings: languages)
        XCTAssertEqual(spanish.codes, ["es", "en"])
        XCTAssertEqual(spanish.identifiers.first, "es-AR")
        let english = RemoteTranscriptionLanguages.current(dictation: "en-US", settings: languages)
        XCTAssertEqual(english.codes, ["en", "es"])

        // One entry a language, whatever the regions.
        XCTAssertEqual(RemoteTranscriptionLanguages(identifiers: ["es-AR", "es-ES", "en-GB", "en-US"]).identifiers, ["es-AR", "en-GB"])
    }

    func testTheTranscriptsLanguageIsReadFromItsWords() {
        XCTAssertEqual(englishFirst.identifier(of: "Che, mañana a las diez tengo una reunión con el equipo. ¿Vos podés venir?"), "es-AR")
        XCTAssertEqual(spanishFirst.identifier(of: "Tomorrow at ten I have a meeting with the design team about the new keyboard."), "en-US")
        // Spanish with English words in it is still Spanish.
        XCTAssertEqual(englishFirst.identifier(of: "Mañana tengo el standup con el equipo y después hacemos el deploy del release."), "es-AR")
        // One language is that language, and nothing to read is the dictation's own.
        XCTAssertEqual(RemoteTranscriptionLanguages(identifiers: ["en-US"]).identifier(of: "Hola, ¿cómo andás?"), "en-US")
        XCTAssertEqual(englishFirst.identifier(of: ""), "en-US")
    }

    // MARK: - Live words

    func testTheLiveSessionAsksForTheStreamingModelInTheSameLanguages() throws {
        let url = try XCTUnwrap(ElevenLabsScribeLive.url(languages: ["es", "en"]))
        XCTAssertEqual(url.scheme, "wss")
        XCTAssertEqual(url.host, "api.elevenlabs.io")
        XCTAssertEqual(url.path, "/v1/speech-to-text/realtime")
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query, [
            URLQueryItem(name: "model_id", value: "scribe_v3_live"),
            URLQueryItem(name: "audio_format", value: "pcm_16000"),
            URLQueryItem(name: "commit_strategy", value: "vad"),
            URLQueryItem(name: "language_code", value: "es"),
            URLQueryItem(name: "secondary_languages", value: "en"),
        ])
        let request = try XCTUnwrap(ElevenLabsScribeLive.request(languages: ["es"], apiKey: "key-1"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "key-1")
        // The key is in a header, never in the address.
        XCTAssertFalse(request.url?.absoluteString.contains("key-1") ?? true)
    }

    func testAudioGoesUpAsTheServicesMessage() throws {
        let pcm = Data([1, 2, 3, 4])
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ElevenLabsScribeLive.audioMessage(pcm).utf8)) as? [String: Any])
        XCTAssertEqual(message["message_type"] as? String, "input_audio_chunk")
        XCTAssertEqual(message["audio_base_64"] as? String, pcm.base64EncodedString())
        XCTAssertEqual(message["commit"] as? Bool, false)
        XCTAssertEqual(message["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(ElevenLabsLiveTranscriber.pieceBytes, 3_200)
    }

    func testTheServicesMessagesBecomeTheWordsOnScreen() {
        XCTAssertEqual(ElevenLabsScribeLive.event(from: #"{"message_type":"session_started","session_id":"s","config":{}}"#), .started)
        XCTAssertEqual(ElevenLabsScribeLive.event(from: #"{"message_type":"partial_transcript","text":"Che, mañana","turn_probability":0.02}"#), .partial("Che, mañana"))
        XCTAssertEqual(ElevenLabsScribeLive.event(from: #"{"message_type":"committed_transcript","text":"Che, mañana a las diez."}"#), .committed("Che, mañana a las diez."))
        XCTAssertEqual(ElevenLabsScribeLive.event(from: #"{"message_type":"auth_error","error":"bad key"}"#), .failed("auth_error"))
        XCTAssertEqual(ElevenLabsScribeLive.event(from: #"{"message_type":"quota_exceeded","error":"none left"}"#), .failed("quota_exceeded"))
        XCTAssertEqual(ElevenLabsScribeLive.event(from: #"{"message_type":"something_new"}"#), .other)
        XCTAssertEqual(ElevenLabsScribeLive.event(from: "not json"), .other)

        // The stretch still being heard: its last two words may change, so they are tentative.
        XCTAssertEqual(
            ElevenLabsScribeLive.transcript(committed: [], partial: "Che, mañana a las diez tengo"),
            LiveTranscript(settled: "Che, mañana a las", tentative: "diez tengo")
        )
        // A stretch the service settled stays, and the next one starts after it.
        XCTAssertEqual(
            ElevenLabsScribeLive.transcript(committed: ["Che, mañana a las diez."], partial: "Tomorrow at ten I"),
            LiveTranscript(settled: "Che, mañana a las diez. Tomorrow at", tentative: "ten I")
        )
        XCTAssertEqual(
            ElevenLabsScribeLive.transcript(committed: ["Che, mañana a las diez.", " "], partial: ""),
            LiveTranscript(settled: "Che, mañana a las diez.", tentative: "")
        )
    }

    func testNoLiveWordsFromTheServiceWithoutTheSwitchAndAKey() throws {
        let languages = spanishFirst
        XCTAssertNil(RemoteTranscription.liveSource(sampleRate: 48_000, settings: settings, languages: languages, log: { _ in }))
        settings.isEnabled = true
        XCTAssertNil(RemoteTranscription.liveSource(sampleRate: 48_000, settings: settings, languages: languages, log: { _ in }))
    }

    // MARK: - Where the key is kept

    func testTheKeychainKeepsAndForgetsAKey() throws {
        let keychain = RemoteTranscriptionKeychain(service: "anomaly.hex.mobile.tests.\(UUID().uuidString)")
        do {
            try keychain.setKey("key-1", for: .elevenLabsScribeV3)
        } catch {
            throw XCTSkip("this test host has no Keychain: \(error)")
        }
        XCTAssertEqual(keychain.key(for: .elevenLabsScribeV3), "key-1")
        try keychain.setKey("key-2", for: .elevenLabsScribeV3)
        XCTAssertEqual(keychain.key(for: .elevenLabsScribeV3), "key-2")
        try keychain.setKey(nil, for: .elevenLabsScribeV3)
        XCTAssertNil(keychain.key(for: .elevenLabsScribeV3))
    }

    // MARK: - Labs

    func testLabsSaysWhereDictationsGo() {
        let line = RemoteTranscriptionSettingsSection.line
        let none = line(false, false, nil, "ElevenLabs")
        let saved = line(true, false, nil, "ElevenLabs")
        let refused = line(true, false, .keyRefused, "ElevenLabs")
        let unreachable = line(true, false, .unreachable, "ElevenLabs")
        let unsaved = line(false, true, nil, "ElevenLabs")
        XCTAssertEqual(Set([none, saved, refused, unreachable, unsaved]).count, 5)
        XCTAssertTrue([none, saved, refused, unreachable].allSatisfy { $0.contains("ElevenLabs") })
        XCTAssertEqual(line(true, false, .timedOut, "ElevenLabs"), unreachable)
    }

    // MARK: - The real service (opt-in)

    /// With `ELEVENLABS_API_KEY` set (`TEST_RUNNER_ELEVENLABS_API_KEY` for xcodebuild), the
    /// bundled two-second recording goes to the real service and words come back. Without
    /// it, as in every ordinary run, nothing leaves the Mac.
    func testTheRealServiceTranscribesARecording() async throws {
        guard let key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"], !key.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_ELEVENLABS_API_KEY to run against ElevenLabs")
        }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "term-hex-1", withExtension: "wav"))
        let heard = try await RemoteTranscription.transcribe(
            url,
            plan: RemoteTranscriptionPlan(vendor: .elevenLabsScribeV3, apiKey: key),
            languages: englishFirst,
            hints: ["Hex"],
            audioSeconds: 2
        )
        XCTAssertFalse(heard.text.isEmpty)
        XCTAssertEqual(heard.language, "en-US")
    }

    /// The same recording through the streaming model, a tenth of a second at a time as the
    /// keyboard's capture sends it: words arrive while it is still going.
    func testTheRealServiceSendsLiveWords() async throws {
        guard let key = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"], !key.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_ELEVENLABS_API_KEY to run against ElevenLabs")
        }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "term-hex-1", withExtension: "wav"))
        let samples = try XCTUnwrap(WAVFile.pcm16kMono(in: Data(contentsOf: url)))
        let source = try XCTUnwrap(ElevenLabsLiveTranscriber(
            sampleRate: 16_000, languages: ["en", "es"], apiKey: key, log: { _ in }
        ))
        let words = expectation(description: "live words")
        words.assertForOverFulfill = false
        var failure: String?
        source.onUpdate = { transcript in
            if !transcript.isEmpty { words.fulfill() }
        }
        source.onFailure = { reason in
            failure = reason
            words.fulfill()
        }
        // The recording, then two seconds of silence so the service finishes its words.
        var audio = Data()
        audio.append(samples)
        audio.append(Data(count: 64_000))
        var sent = 0
        while sent < audio.count {
            source.append(audio.subdata(in: sent..<min(audio.count, sent + 3_200)))
            sent += 3_200
            try await Task.sleep(for: .milliseconds(100))
        }
        await fulfillment(of: [words], timeout: 20)
        source.stop()
        XCTAssertNil(failure)
    }
}
