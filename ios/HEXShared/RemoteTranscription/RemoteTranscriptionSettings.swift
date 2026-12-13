import Foundation

/// A speech service outside the iPhone that Labs › Remote transcription can send a dictation's
/// audio to. One for now; a new one is a case here, its client, and its line in
/// `RemoteTranscription.transcribe` and `RemoteTranscription.liveSource`.
nonisolated enum RemoteTranscriptionVendor: String, CaseIterable, Sendable {
    /// ElevenLabs' Scribe v3 for the recording (`ElevenLabsScribe`) and Scribe v3 Live for the
    /// words shown while it records (`ElevenLabsScribeLive`).
    case elevenLabsScribeV3 = "elevenlabs.scribe-v3"

    /// The service's own name, the same in every language.
    var displayName: String {
        switch self {
        case .elevenLabsScribeV3: "ElevenLabs Scribe v3"
        }
    }

    /// Who receives the audio, for the lines that say where a dictation goes.
    var company: String {
        switch self {
        case .elevenLabsScribeV3: "ElevenLabs"
        }
    }
}

/// Labs › Remote transcription, in the shared App Group so in-keyboard dictation reads it too.
/// Off by default. While it is on and the picked service has an API key
/// (`RemoteTranscriptionKeyStoring`), a dictation's recording goes to that service instead of
/// the speech model on the iPhone, which still transcribes whenever the service can't be
/// reached, refuses the key or takes too long. Off, or without a key, nothing leaves the
/// iPhone and dictation is exactly as it is without the switch.
nonisolated struct RemoteTranscriptionSettings: Sendable {
    static let enabledKey = "experiments.remoteTranscription"
    static let vendorKey = "experiments.remoteTranscription.vendor"
    static let problemKey = "experiments.remoteTranscription.lastProblem"

    /// `UserDefaults` is safe to use from any thread, though it doesn't say so.
    private nonisolated(unsafe) let defaults: UserDefaults?
    private let keys: RemoteTranscriptionKeyStoring

    init(
        defaults: UserDefaults? = KeyboardBridge.sharedDefaults,
        keys: RemoteTranscriptionKeyStoring = RemoteTranscriptionKeychain()
    ) {
        self.defaults = defaults
        self.keys = keys
    }

    var isEnabled: Bool {
        get { defaults?.bool(forKey: Self.enabledKey) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Self.enabledKey) }
    }

    /// The service picked in Labs: the first one until another is picked, and again if the
    /// stored one is no longer offered.
    var vendor: RemoteTranscriptionVendor {
        get {
            defaults?.string(forKey: Self.vendorKey).flatMap(RemoteTranscriptionVendor.init(rawValue:))
                ?? RemoteTranscriptionVendor.allCases[0]
        }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Self.vendorKey) }
    }

    /// Whether the picked service has a key saved.
    var hasKey: Bool {
        keys.key(for: vendor) != nil
    }

    func saveKey(_ key: String) throws {
        try keys.setKey(key.trimmingCharacters(in: .whitespacesAndNewlines), for: vendor)
    }

    func removeKey() throws {
        try keys.setKey(nil, for: vendor)
    }

    /// The last dictation's problem with the service, nil once one came back from it.
    var lastProblem: RemoteTranscriptionProblem? {
        defaults?.string(forKey: Self.problemKey).flatMap(RemoteTranscriptionProblem.init(rawValue:))
    }

    func note(_ problem: RemoteTranscriptionProblem?) {
        if let problem {
            defaults?.set(problem.rawValue, forKey: Self.problemKey)
        } else if defaults?.object(forKey: Self.problemKey) != nil {
            defaults?.removeObject(forKey: Self.problemKey)
        }
    }

    /// The service and key a dictation goes to, or nil while the switch is off or the picked
    /// service has no key: the only place that decides whether audio leaves the iPhone.
    var active: RemoteTranscriptionPlan? {
        guard isEnabled else { return nil }
        let vendor = vendor
        guard let key = keys.key(for: vendor), !key.isEmpty else { return nil }
        return RemoteTranscriptionPlan(vendor: vendor, apiKey: key)
    }
}

/// One dictation's service and key, read once when it starts.
nonisolated struct RemoteTranscriptionPlan: Equatable, Sendable {
    let vendor: RemoteTranscriptionVendor
    let apiKey: String
}
