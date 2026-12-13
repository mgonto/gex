import Foundation
import Security

/// Where a remote service's API key is kept. Tests pass their own.
protocol RemoteTranscriptionKeyStoring: Sendable {
    func key(for vendor: RemoteTranscriptionVendor) -> String?
    /// Saves the key, or removes it when `key` is nil or empty.
    func setKey(_ key: String?, for vendor: RemoteTranscriptionVendor) throws
}

/// The iPhone's Keychain, in the App Group so the keyboard reads the key Hex saved. Never in
/// the settings the App Group's defaults hold: those are a plain file, and they go into a
/// backup. The item stays on this iPhone (`ThisDeviceOnly`: no iCloud Keychain, no restore
/// onto another device) and can be read once the iPhone has been unlocked after a restart,
/// which is when a keyboard can dictate at all.
nonisolated struct RemoteTranscriptionKeychain: RemoteTranscriptionKeyStoring {
    static let service = "anomaly.hex.mobile.remote-transcription"

    /// The Keychain's own status. Labs says the key wasn't saved in its own words.
    struct Failure: Error, Equatable {
        let status: OSStatus
    }

    /// The access group the app and the keyboard share. An unsigned simulator build has no
    /// groups at all, so there the item is the process's own (`nil`).
    private let accessGroup: String?
    private let service: String

    /// Tests pass a service of their own, so they never touch a saved key.
    init(accessGroup: String? = KeyboardBridge.appGroup, service: String = RemoteTranscriptionKeychain.service) {
        self.accessGroup = accessGroup
        self.service = service
    }

    func key(for vendor: RemoteTranscriptionVendor) -> String? {
        for group in groups {
            var query = base(vendor, group: group)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data,
                  let key = String(data: data, encoding: .utf8), !key.isEmpty else { continue }
            return key
        }
        return nil
    }

    func setKey(_ key: String?, for vendor: RemoteTranscriptionVendor) throws {
        for group in groups {
            SecItemDelete(base(vendor, group: group) as CFDictionary)
        }
        guard let key, !key.isEmpty else { return }
        var status = errSecMissingEntitlement
        for group in groups {
            var item = base(vendor, group: group)
            item[kSecValueData as String] = Data(key.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecSuccess { return }
        }
        throw Failure(status: status)
    }

    /// The shared group first, then the process's own for a build signed without it.
    private var groups: [String?] {
        accessGroup == nil ? [nil] : [accessGroup, nil]
    }

    private func base(_ vendor: RemoteTranscriptionVendor, group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: vendor.rawValue,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }
}
