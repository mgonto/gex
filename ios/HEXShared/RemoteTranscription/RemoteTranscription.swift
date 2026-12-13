import Foundation

/// Why the last dictation didn't come from the remote service, for Labs to say.
nonisolated enum RemoteTranscriptionProblem: String, Sendable {
    /// The service refused the key (HTTP 401 or 403).
    case keyRefused
    /// No connection, or the service couldn't be reached.
    case unreachable
    case timedOut
    /// The service answered with an error, or with something Hex couldn't read.
    case refused
    /// Hex couldn't read its own recording.
    case unreadableRecording
}

/// Labs › Remote transcription's one way out of the iPhone, for the app's dictation and the
/// keyboard's own: a finished recording goes to the picked service and its transcript comes
/// back (`attempt`), and the words shown while the keyboard records come from the same
/// service's streaming model (`liveSource`). Every failure is the caller's cue to transcribe
/// on the iPhone as it does without the switch, so a dictation is never lost to the network.
nonisolated enum RemoteTranscription {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// What the service heard.
    struct Heard: Equatable, Sendable {
        let text: String
        /// The language the text is in (BCP 47), one of the languages sent.
        let language: String
        let vendor: RemoteTranscriptionVendor
    }

    enum Failure: Error, Equatable {
        case problem(RemoteTranscriptionProblem)
        /// The service answered and heard no words.
        case noWords
    }

    /// No cache, no cookies, nothing on disk; a request that can't connect fails at once
    /// rather than waiting for a network.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    /// How long a recording's transcript is waited for before the iPhone transcribes it
    /// instead: the service answers a short dictation in about a second.
    static func deadline(audioSeconds: Double) -> Double {
        10 + max(0, audioSeconds) / 4
    }

    /// The recording at `url` transcribed by the active service, or nil when the switch is
    /// off, no key is saved, or the service failed (noted for Labs, `log`ged without any
    /// dictated words): then the caller transcribes on the iPhone. Throws only when the
    /// dictation itself was cancelled. `dropsFillers` asks the service to leave out filler
    /// words and false starts, which callers set from Clean up what I say
    /// (`DictationPipeline.Preferences.remoteDropsFillers`); Hex's own clean-up still runs on
    /// the transcript as it does on the iPhone's.
    static func attempt(
        _ url: URL,
        hints: [String],
        dropsFillers: Bool = false,
        audioSeconds: Double,
        languages: RemoteTranscriptionLanguages,
        settings: RemoteTranscriptionSettings = RemoteTranscriptionSettings(),
        transport: Transport? = nil,
        log: @Sendable (String) -> Void = { _ in }
    ) async throws -> Heard? {
        guard let plan = settings.active else { return nil }
        let started = Date()
        do {
            let heard = try await transcribe(
                url,
                plan: plan,
                languages: languages,
                hints: hints,
                dropsFillers: dropsFillers,
                audioSeconds: audioSeconds,
                transport: transport
            )
            settings.note(nil)
            log(String(
                format: "remote: %@ transcribed %.1f s of audio in %.2f s, %d chars, %@",
                plan.vendor.rawValue, audioSeconds, Date().timeIntervalSince(started), heard.text.count, heard.language
            ))
            return heard
        } catch is CancellationError {
            throw CancellationError()
        } catch Failure.noWords {
            // Nothing to insert either way: the iPhone's model says so in its own words.
            settings.note(nil)
            log("remote: \(plan.vendor.rawValue) heard no words")
            return nil
        } catch {
            let problem = Self.problem(for: error)
            settings.note(problem)
            log(String(
                format: "remote: %@ failed after %.2f s (%@), transcribing on this iPhone",
                plan.vendor.rawValue, Date().timeIntervalSince(started), problem.rawValue
            ))
            return nil
        }
    }

    static func transcribe(
        _ url: URL,
        plan: RemoteTranscriptionPlan,
        languages: RemoteTranscriptionLanguages,
        hints: [String],
        dropsFillers: Bool = false,
        audioSeconds: Double,
        transport: Transport? = nil
    ) async throws -> Heard {
        guard let file = try? Data(contentsOf: url, options: .mappedIfSafe), !file.isEmpty else {
            throw Failure.problem(.unreadableRecording)
        }
        let send = transport ?? { try await session.data(for: $0) }
        let text: String
        switch plan.vendor {
        case .elevenLabsScribeV3:
            let request = ElevenLabsScribe.request(
                audio: ElevenLabsScribe.audio(from: file, name: url.lastPathComponent),
                options: ElevenLabsScribe.Options(languages: languages.codes, keyterms: hints, dropsFillers: dropsFillers),
                apiKey: plan.apiKey
            )
            let (body, response) = try await withDeadline(deadline(audioSeconds: audioSeconds)) {
                try await send(request)
            }
            let written = try ElevenLabsScribe.text(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: body)
            text = BorrowedWordQuotes.removed(from: written, languages: languages.codes)
        }
        guard !text.isEmpty else { throw Failure.noWords }
        return Heard(
            text: text,
            language: languages.identifier(of: text) ?? languages.identifiers.first ?? "en-US",
            vendor: plan.vendor
        )
    }

    static func problem(for error: Error) -> RemoteTranscriptionProblem {
        switch error {
        case Failure.problem(let problem):
            return problem
        case ElevenLabsScribe.Failure.refused(let status):
            return status == 401 || status == 403 ? .keyRefused : .refused
        case let error as URLError:
            return error.code == .timedOut ? .timedOut : .unreachable
        default:
            return .refused
        }
    }

    /// Runs `work`, and gives up (cancelling it) once `seconds` have passed.
    static func withDeadline<Value: Sendable>(
        _ seconds: Double,
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw Failure.problem(.timedOut)
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw Failure.problem(.timedOut) }
            return value
        }
    }

    /// The words while the keyboard records, from the active service's streaming model, or
    /// nil when the switch is off or no key is saved: then the keyboard's own live words run
    /// as they do without it.
    @MainActor
    static func liveSource(
        sampleRate: Double,
        settings: RemoteTranscriptionSettings = RemoteTranscriptionSettings(),
        languages: @autoclosure () -> RemoteTranscriptionLanguages = .current(),
        log: @escaping (String) -> Void
    ) -> LiveTranscriptSource? {
        guard let plan = settings.active else { return nil }
        switch plan.vendor {
        case .elevenLabsScribeV3:
            return ElevenLabsLiveTranscriber(
                sampleRate: sampleRate,
                languages: languages().codes,
                apiKey: plan.apiKey,
                log: log
            )
        }
    }
}

extension DictationPipeline.Preferences {
    /// Whether a service that can leave out filler words and false starts is asked to: where
    /// Hex's own Clean up what I say takes them out, which is with its switch on and never in
    /// Verbatim.
    var remoteDropsFillers: Bool {
        cleanupTagger && style != .verbatim
    }
}
