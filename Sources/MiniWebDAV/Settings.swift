import Foundation
import Security

/// Persistence: UserDefaults for plain settings, Keychain for the password.
enum Settings {
    private static var defaults: UserDefaults { .standard }

    private enum Key {
        static let folder = "folderPath"
        static let username = "username"
        static let port = "port"
        static let autoStart = "autoStart"
    }

    static let defaultPort = 8080

    static var folderPath: String {
        get { defaults.string(forKey: Key.folder) ?? "" }
        set { defaults.set(newValue, forKey: Key.folder) }
    }

    static var username: String {
        get { defaults.string(forKey: Key.username) ?? "" }
        set { defaults.set(newValue, forKey: Key.username) }
    }

    static var port: Int {
        get { defaults.object(forKey: Key.port) as? Int ?? defaultPort }
        set { defaults.set(newValue, forKey: Key.port) }
    }

    static var autoStart: Bool {
        get { defaults.bool(forKey: Key.autoStart) }
        set { defaults.set(newValue, forKey: Key.autoStart) }
    }
}

/// Generic-password Keychain item, service "MiniWebDAV".
enum Keychain {
    private static let service = "MiniWebDAV"
    private static let account = "password"

    private static var baseQuery: [String: Any] {
        // Data protection keychain: access is tied to the team's keychain access group
        // (see MiniWebDAV.entitlements), not to each build's code signature, so there are no prompts.
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecUseDataProtectionKeychain as String: true]
    }

    static func loadPassword() -> String {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func savePassword(_ password: String) {
        let data = Data(password.utf8)
        let status = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = baseQuery
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(query as CFDictionary, nil)
        }
    }
}
