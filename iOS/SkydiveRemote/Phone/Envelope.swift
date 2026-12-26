import CryptoKit
import Foundation

/// The sealed messages the helper understands (iCTRL's "v1" envelope). Each one
/// has its own random nonce, and a reply only opens if it answers that nonce.
enum Envelope {
    enum Failure: Error { case malformed, forged }

    static func seal(_ plain: Data, key: Data, nonce: Data = random(16), now: Date = .now) throws -> (body: Data, nonce: Data) {
        guard key.count == 32, nonce.count == 16 else { throw Failure.malformed }
        let secret = pad(plain, with: mac(key, "ictrl-v1|enc-req", nonce), nonce)
        let time = UInt64(max(0, now.timeIntervalSince1970))
        let name = Data(SHA256.hash(data: key).prefix(4))
        let tag = mac(mac(key, "ictrl-v1|mac", nonce), "v1", name + bytes(time) + nonce + secret)
        let body: [String: Any] = ["v": 1, "tok": hex(name), "ts": time, "nonce": hex(nonce), "ct": secret.base64EncodedString(), "tag": hex(tag)]
        return (try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]), nonce)
    }

    static func open(_ reply: Data, key: Data, nonce: Data) throws -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["v"] as? Int == 1,
              let text = object["ct"] as? String, let secret = Data(base64Encoded: text),
              let tag = (object["tag"] as? String).flatMap(unhex), let echoed = object["nonce"] as? String else { throw Failure.malformed }
        guard echoed == hex(nonce),
              HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: Data("resp".utf8) + nonce + secret,
                                                     using: SymmetricKey(data: mac(key, "ictrl-v1|mac", nonce))) else { throw Failure.forged }
        return pad(secret, with: mac(key, "ictrl-v1|enc-resp", nonce), nonce)
    }

    /// The key arrives covered by a secret that only this app and the helper can work out.
    static func unwrap(_ covered: Data, mine: Curve25519.KeyAgreement.PrivateKey, theirs: Data) throws -> Data {
        guard covered.count == 32, let other = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs) else { throw Failure.malformed }
        let shared = try mine.sharedSecretFromKeyAgreement(with: other).withUnsafeBytes { Data($0) }
        let cover = mac(mac(shared, "ictrl-pair", mine.publicKey.rawRepresentation + theirs), "ictrl-wrap", Data())
        return Data(zip(covered, cover).map(^))
    }

    /// Shown here and in the helper's notification. If they differ, something else answered.
    static func fingerprint(_ key: Data) -> String { hex(Data(SHA256.hash(data: key).prefix(4))) }

    static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }
    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    static func unhex(_ text: String) -> Data? {
        let digits = Array(text.utf8)
        guard digits.count % 2 == 0, digits.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        func value(_ digit: UInt8) -> UInt8 { digit < 58 ? digit - 48 : digit - 87 }
        return Data(stride(from: 0, to: digits.count, by: 2).map { value(digits[$0]) << 4 | value(digits[$0 + 1]) })
    }

    private static func mac(_ key: Data, _ label: String, _ rest: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8) + rest, using: SymmetricKey(data: key)))
    }
    private static func bytes(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    private static func pad(_ data: Data, with key: Data, _ nonce: Data) -> Data {
        var out = Data(capacity: data.count), index: UInt32 = 0, input = Data(data)
        while !input.isEmpty {
            let block = Data(HMAC<SHA256>.authenticationCode(for: nonce + withUnsafeBytes(of: index.bigEndian) { Data($0) }, using: SymmetricKey(data: key)))
            out.append(contentsOf: zip(input.prefix(32), block).map(^))
            input = Data(input.dropFirst(32))
            index += 1
        }
        return out
    }
}
