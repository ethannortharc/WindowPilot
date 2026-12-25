import Foundation
import Security

// MARK: - APIKeys

/// API keys in the user's Keychain, one per service address.
public enum APIKeys {

    private static func query(_ origin: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "WindowPilot AI",
            kSecAttrAccount: origin,
        ]
    }

    public static func read(_ origin: String) -> String {
        var query = query(origin)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// An empty key removes the entry.
    /// - Returns: whether the Keychain took it.
    @discardableResult
    public static func save(_ key: String, for origin: String) -> Bool {
        let query = query(origin)
        if key.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = [kSecValueData: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query.merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
