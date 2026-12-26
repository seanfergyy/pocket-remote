import Foundation
import Security

/// Two secrets, each on this iPhone only: the Claude API key and the helper's key.
/// They never sync, never appear on screen again, and go away if the passcode is turned off.
enum Locker: String {
    case claude, helper

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "skydive-remote.phone", kSecAttrAccount as String: rawValue]
    }
    #if DEBUG && targetEnvironment(simulator)
    private static let access = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    #else
    private static let access = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    #endif

    func load() -> Data? {
        var query = base
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }
    func save(_ data: Data) -> Bool {
        clear()
        var item = base
        item[kSecAttrAccessible as String] = Self.access
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
    func clear() { SecItemDelete(base as CFDictionary) }
}
