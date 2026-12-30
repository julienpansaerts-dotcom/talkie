import Foundation
import Security

/// Synchronisé par le trousseau iCloud : le compte survit à un changement d'iPhone.
struct IdentityKeychain {
    private let base: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "talkie",
        kSecAttrAccount: "identity",
    ]

    func load() -> Identity? {
        var query = base
        query[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Identity.self, from: data)
    }

    func save(_ identity: Identity?) {
        var query = base
        query[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
        SecItemDelete(query as CFDictionary)
        guard let identity, let data = try? JSONEncoder().encode(identity) else { return }
        var item = base
        item[kSecAttrSynchronizable] = true
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecValueData] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { print("Trousseau : erreur \(status)") }
    }
}
