import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// A private key that cannot leave this iPhone. The Secure Enclave makes and
/// keeps it, and signs only after Face ID, Touch ID or the passcode.
struct PhoneKey {
    /// Not the key itself. Only this iPhone's Secure Enclave can use it.
    let sealed: Data

    static var ready: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return true
        #else
        return SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    // The simulator has no Secure Enclave policy to test. Never compiled for an iPhone.
    static func make() throws -> PhoneKey { PhoneKey(sealed: P256.Signing.PrivateKey().rawRepresentation) }
    func publicKey() throws -> Data { try P256.Signing.PrivateKey(rawRepresentation: sealed).publicKey.x963Representation }
    func sign(_ message: Data, _ context: LAContext) throws -> Data {
        try P256.Signing.PrivateKey(rawRepresentation: sealed).signature(for: message).rawRepresentation
    }
    #else
    static func make() throws -> PhoneKey {
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                          [.privateKeyUsage, .userPresence], nil) else { throw Vault.Failure.unavailable }
        return PhoneKey(sealed: try SecureEnclave.P256.Signing.PrivateKey(accessControl: access).dataRepresentation)
    }
    func publicKey() throws -> Data {
        try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: sealed).publicKey.x963Representation
    }
    /// Shows the Face ID prompt unless `context` was just used for one.
    func sign(_ message: Data, _ context: LAContext) throws -> Data {
        try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: sealed, authenticationContext: context)
            .signature(for: message).rawRepresentation
    }
    #endif
}

struct Pairing: Codable, Equatable {
    let address: URL
    let device: UUID
    let sealed: Data
}

/// Remembers which Mac this iPhone is paired with. There is no token or
/// password in here. It never syncs or moves to another phone, and iOS erases
/// it if the passcode is turned off.
enum Vault {
    enum Failure: Error { case unavailable }

    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "skydive-remote.pairing",
        kSecAttrAccount as String: "mac"
    ]
    #if DEBUG && targetEnvironment(simulator)
    private static let access = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    #else
    private static let access = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    #endif

    static func load() -> Pairing? {
        var query = base
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let saved = try? JSONDecoder().decode(Pairing.self, from: data),
              Address.parse(saved.address.absoluteString)?.url == saved.address else { return nil }
        return saved
    }
    static func save(_ pairing: Pairing) throws {
        clear()
        var item = base
        item[kSecAttrAccessible as String] = access
        item[kSecValueData as String] = try JSONEncoder().encode(pairing)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
    }
    static func clear() { SecItemDelete(base as CFDictionary) }
}
