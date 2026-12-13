import SwiftUI

/// Settings › Labs › Dictation › Remote transcription card (off by default). One switch;
/// turning it on reveals the service to send dictations to and that service's API key, which
/// goes to the Keychain and is never shown again. Until a key is saved nothing leaves the
/// iPhone, whatever the switch says (`RemoteTranscriptionSettings.active`).
struct RemoteTranscriptionSettingsSection: View {
    @Binding var revision: Int
    @State private var keyDraft = ""
    @State private var hasKey = RemoteTranscriptionSettings().hasKey
    @State private var saveFailed = false
    @FocusState private var keyFocused: Bool

    private var isEnabled: Bool {
        _ = revision
        return RemoteTranscriptionSettings().isEnabled
    }

    private var vendor: RemoteTranscriptionVendor {
        _ = revision
        return RemoteTranscriptionSettings().vendor
    }

    var body: some View {
        SettingsCard {
            SettingsToggleRow(
                title: String(localized: "Remote transcription"),
                detail: String(localized: "Sends what you dictate to a speech service you pick, with your own key. Off, your voice stays on this iPhone."),
                isOn: Binding(
                    get: { isEnabled },
                    set: { enabled in
                        RemoteTranscriptionSettings().isEnabled = enabled
                        revision += 1
                    }
                )
            )
            .accessibilityIdentifier("remote-transcription-switch")

            if isEnabled {
                SettingsDivider()
                serviceRow
                SettingsDivider()
                keyRow
            }
        }
        .onAppear { hasKey = RemoteTranscriptionSettings().hasKey }
    }

    private var serviceRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsAdaptiveRow(title: String(localized: "Service")) {
                Menu {
                    ForEach(RemoteTranscriptionVendor.allCases, id: \.self) { candidate in
                        Button {
                            RemoteTranscriptionSettings().vendor = candidate
                            hasKey = RemoteTranscriptionSettings().hasKey
                            keyDraft = ""
                            revision += 1
                        } label: {
                            if vendor == candidate {
                                Label(candidate.displayName, systemImage: "checkmark")
                            } else {
                                Text(candidate.displayName)
                            }
                        }
                    }
                } label: {
                    SettingsMenuValue(value: vendor.displayName)
                }
                .accessibilityLabel(String(localized: "Service"))
                .accessibilityIdentifier("remote-transcription-service")
            }
            Text("The service is told to expect your dictation language and your other keyboards' languages, and gets the same word hints as the model on this iPhone. Without a connection, Hex dictates on this iPhone.")
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
    }

    private var keyRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !hasKey {
                SecureField(String(localized: "API key"), text: $keyDraft)
                    .font(.body)
                    .foregroundStyle(HexTheme.textBase)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($keyFocused)
                    .onSubmit(save)
                    .accessibilityIdentifier("remote-transcription-key")
                    .accessibilityLabel(String(localized: "API key"))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 38)
                    .background(
                        HexTheme.layer01,
                        in: RoundedRectangle(cornerRadius: HexTheme.controlRadius, style: .continuous)
                    )
            }

            Text(Self.line(hasKey: hasKey, saveFailed: saveFailed, problem: lastProblem, company: vendor.company))
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("remote-transcription-status")

            HStack(spacing: 12) {
                if hasKey {
                    Button("Remove key") {
                        try? RemoteTranscriptionSettings().removeKey()
                        RemoteTranscriptionSettings().note(nil)
                        hasKey = RemoteTranscriptionSettings().hasKey
                        revision += 1
                    }
                    .accessibilityIdentifier("remote-transcription-remove-key")
                } else {
                    Button("Save key", action: save)
                        .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("remote-transcription-save-key")
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HexTheme.textBase)
            .buttonStyle(MultilingualStatusButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var lastProblem: RemoteTranscriptionProblem? {
        _ = revision
        return RemoteTranscriptionSettings().lastProblem
    }

    private func save() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try RemoteTranscriptionSettings().saveKey(key)
            RemoteTranscriptionSettings().note(nil)
            saveFailed = false
            keyDraft = ""
            keyFocused = false
        } catch {
            saveFailed = true
        }
        hasKey = RemoteTranscriptionSettings().hasKey
        revision += 1
    }

    /// Where dictations go right now, in one line: the service once it has a key, this iPhone
    /// until then, and what went wrong when the last dictation fell back to this iPhone.
    static func line(hasKey: Bool, saveFailed: Bool, problem: RemoteTranscriptionProblem?, company: String) -> String {
        if saveFailed {
            return String(localized: "Hex couldn't save the key. Your voice stays on this iPhone.")
        }
        guard hasKey else {
            return String(localized: "Until you save a key from \(company), your voice stays on this iPhone.")
        }
        switch problem {
        case nil:
            return String(localized: "Key saved. Your dictations go to \(company).")
        case .keyRefused:
            return String(localized: "\(company) refused this key, so Hex dictated on this iPhone.")
        case .unreachable, .timedOut, .refused, .unreadableRecording:
            return String(localized: "Hex couldn't get the last dictation from \(company), so it dictated on this iPhone.")
        }
    }
}
