import CryptoKit
import Foundation

/// Why the helper did not do something.
enum HelperError: Error, Equatable {
    /// Nothing is listening. It was not started, or iOS stopped it.
    case notRunning
    /// It no longer knows this app's key.
    case unpaired
    case denied
    case busy(Int)
    /// No answer in time. The action may or may not have happened, so it is never sent again.
    case unanswered
    /// The reply was not sealed with our key.
    case impostor
    /// It refused before doing anything.
    case refused(Refusal)
    case failed(String)
}
enum Refusal: Equatable {
    case unavailable, system, locked, protected, unknown, banner, pairing
    /// Another app is in front.
    case moved(String?)

    init(_ word: String) {
        switch word {
        case "system": self = .system
        case "locked": self = .locked
        case "protected": self = .protected
        case "unknown": self = .unknown
        case "banner": self = .banner
        case "pairing": self = .pairing
        case "moved": self = .moved(nil)
        case let word where word.hasPrefix("moved:"): self = .moved(String(word.dropFirst(6)))
        default: self = .unavailable
        }
    }
}

protocol Hands: Sendable {
    func call(_ method: String, _ values: [String: Any]) async throws -> [String: Any]
}

/// Talks to the helper on this iPhone, and only there.
final class Helper: Hands, @unchecked Sendable {
    /// Where a helper listens and the link that starts it. This version has none, so iPhone
    /// control is off: everything that could reach a helper needs this address first.
    private static let address: (base: URL, link: URL)? = nil
    static var available: Bool { address != nil }
    static var link: URL? { address?.link }

    private let key: Data?
    private let wire: Wire
    init(key: Data?) {
        self.key = key
        wire = Wire(timeout: key == nil ? 75 : 20, direct: true)
    }
    deinit { wire.close() }

    /// True if something answers on the helper's port.
    static func isRunning() async -> Bool {
        guard let base = address?.base else { return false }
        let wire = Wire(timeout: 2, direct: true)
        defer { wire.close() }
        guard let (_, response) = try? await wire.send(URLRequest(url: base.appendingPathComponent("whoami")), limit: 16_384) else { return false }
        return response.statusCode == 200
    }

    /// Asks the person holding this iPhone, in a notification, to let this app in.
    /// `show` gets the fingerprint to compare before they answer.
    static func pair(show: @Sendable (String) async -> Void) async throws -> Data {
        guard available else { throw HelperError.notRunning }
        let mine = Curve25519.KeyAgreement.PrivateKey()
        await show(Envelope.fingerprint(mine.publicKey.rawRepresentation))
        let helper = Helper(key: nil)
        let (data, status) = try await helper.post("pair", JSONSerialization.data(withJSONObject: [
            "client_name": "Skydive Remote", "pub": mine.publicKey.rawRepresentation.base64EncodedString()
        ]), limit: 16_384)
        let reply = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard status == 200, let theirs = (reply["pub"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let covered = (reply["token_ct"] as? String).flatMap(Envelope.unhex) else {
            if status == 403 { throw HelperError.denied }
            if status == 429 { throw HelperError.busy((problem(reply)["retry_after"] as? Int) ?? 30) }
            throw HelperError.failed("The helper gave an answer this app doesn’t understand.")
        }
        let key = try Envelope.unwrap(covered, mine: mine, theirs: theirs)
        // Prove the key works before keeping it.
        _ = try await Helper(key: key).call("is_locked", [:])
        return key
    }

    func call(_ method: String, _ values: [String: Any]) async throws -> [String: Any] {
        guard let key else { throw HelperError.unpaired }
        let plain = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": values])
        let sealed = try Envelope.seal(plain, key: key)
        let (data, status) = try await post("rpc", sealed.body, limit: 2_000_000)
        guard status == 200 else {
            let code = Self.problem((try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])["code"] as? String
            // A 401 means connecting again, unless the clocks differ.
            throw status == 401 && code != "ts_skew" ? HelperError.unpaired : HelperError.failed("The helper refused the request.")
        }
        guard let opened = try? Envelope.open(data, key: key, nonce: sealed.nonce) else { throw HelperError.impostor }
        guard let reply = try? JSONSerialization.jsonObject(with: opened) as? [String: Any] else { throw HelperError.failed("The helper’s answer was not readable.") }
        if let error = reply["error"] as? [String: Any] {
            let message = error["message"] as? String ?? ""
            throw error["code"] as? Int == -32050 ? HelperError.refused(Refusal(message)) : HelperError.failed(String(message.prefix(300)))
        }
        return reply["result"] as? [String: Any] ?? [:]
    }

    private static func problem(_ reply: [String: Any]) -> [String: Any] { reply["error"] as? [String: Any] ?? reply }

    private func post(_ path: String, _ body: Data, limit: Int) async throws -> (Data, Int) {
        guard let base = Self.address?.base else { throw HelperError.notRunning }
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        do {
            let (data, response) = try await wire.send(request, limit: limit)
            return (data, response.statusCode)
        } catch let error as URLError {
            throw [.cannotConnectToHost, .cannotFindHost].contains(error.code) ? HelperError.notRunning : HelperError.unanswered
        } catch is CancellationError { throw CancellationError() } catch { throw HelperError.unanswered }
    }
}
