import Foundation
import Security

/// Optional list of paired iPhones, kept in the login Keychain so a restart
/// does not unpair them. It holds public keys only. Nothing in it can be used
/// to connect.
struct Memory {
    var service = "io.github.seanfergyy.skydive-remote.phones"
    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "paired"]
    }

    func load() -> [Gate.Phone] {
        var query = base
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return [] }
        return (try? JSONDecoder().decode([Gate.Phone].self, from: data)) ?? []
    }
    @discardableResult
    func save(_ phones: [Gate.Phone]) -> Bool {
        guard let data = try? JSONEncoder().encode(phones) else { return false }
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrSynchronizable as String] = false
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
    func clear() { SecItemDelete(base as CFDictionary) }
}
