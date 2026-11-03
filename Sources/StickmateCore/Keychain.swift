import Foundation
import Security

/// Stores secrets (the SoundCloud session, later Spotify tokens) in the macOS Keychain.
/// Nothing secret is ever written to a file or a setting.
public enum Keychain {
    static let service = "Stickmate"

    public enum Account: String, Sendable {
        case soundcloud = "soundcloud-session"
        case spotify = "spotify-refresh-token"
    }

    public static func save(_ value: String, for account: Account) throws {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock   // background sync can read it
        add[kSecAttrLabel as String] = "Stickmate – \(account == .soundcloud ? "SoundCloud" : "Spotify")"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw StickmateError.badResponse("Couldn't save to the Keychain (\(status))")
        }
    }

    public static func load(_ account: Account) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func delete(_ account: Account) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ] as CFDictionary)
    }
}
