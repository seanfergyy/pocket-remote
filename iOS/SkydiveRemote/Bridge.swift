import Foundation

enum BridgeError: Error, Equatable {
    case offline
    /// `reason` is a short fixed word from the Mac, such as "locked" or "sharing".
    case refused(Int, reason: String, message: String)

    var reason: String? {
        if case .refused(_, let reason, _) = self { return reason }
        return nil
    }
    var status: Int? {
        if case .refused(let status, _, _) = self { return status }
        return nil
    }
}

struct InputEvent: Encodable {
    var type: String
    var x: Double?, y: Double?, toX: Double?, toY: Double?, dx: Double?, dy: Double?
    var count: Int?
    var right: Bool?
    var text: String?, key: String?
    var command: Bool?
}

/// Talks to one Mac, through `Wire`.
final class Bridge: Sendable {
    let address: URL
    private let token: String?
    private let wire = Wire(timeout: 12)
    static let largest = 8_000_000

    init(address: URL, token: String? = nil) {
        self.address = address
        self.token = token
    }

    func close() { wire.close() }

    private struct Answer: Decodable { let message: String; let reason: String? }

    private func send(_ path: String, _ body: Data?) async throws -> (Data, HTTPURLResponse, String) {
        var request = URLRequest(url: address.appendingPathComponent(path))
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        // Skydive can take a while to accept a request. The Mac allows 35 seconds.
        if path == "command" { request.timeoutInterval = 40 }
        do {
            let (data, response) = try await wire.send(request, limit: path == "frame" ? Self.largest : 64_000)
            return (data, response, response.mimeType?.lowercased() ?? "")
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw BridgeError.offline
        }
    }

    private func answer(_ reply: (data: Data, response: HTTPURLResponse, type: String)) throws -> String {
        // Another server on the way can answer too. Only a real Remote reply counts.
        guard reply.type == "application/json", let answer = try? JSONDecoder().decode(Answer.self, from: reply.data) else {
            throw BridgeError.offline
        }
        let text = String(answer.message.prefix(300))
        guard reply.response.statusCode == 200 else {
            throw BridgeError.refused(reply.response.statusCode, reason: answer.reason ?? "", message: text)
        }
        return text
    }

    func get(_ path: String) async throws -> String { try answer(try await send(path, nil)) }

    @discardableResult
    func post(_ path: String, _ body: some Encodable = [String: String]()) async throws -> String {
        try answer(try await send(path, JSONEncoder().encode(body)))
    }

    func frame() async throws -> Data {
        let reply = try await send("frame", nil)
        if reply.1.statusCode == 200, reply.2 == "image/jpeg" { return reply.0 }
        _ = try answer(reply)
        throw BridgeError.offline
    }

    // MARK: Pairing and sessions. `sign` is where Face ID happens.

    private struct PairBody: Encodable { let code: String, name: String, key: Data, signature: Data }
    private struct SessionBody: Encodable { let device: UUID, nonce: String, signature: Data }

    func pair(host: String, code: String, name: String, key: Data, sign: (Data) throws -> Data) async throws -> UUID {
        let code = Proof.clean(code: code)
        let signature = try sign(Proof.pairing(host: host, key: key, code: code))
        guard let id = UUID(uuidString: try await post("app/pair", PairBody(code: code, name: name, key: key, signature: signature)))
        else { throw BridgeError.offline }
        return id
    }

    /// Returns a token for this session. It is only ever kept in memory.
    func open(host: String, device: UUID, sign: (Data) throws -> Data) async throws -> String {
        let nonce = try await get("app/challenge")
        guard nonce.count == 64, nonce.allSatisfy(\.isHexDigit) else { throw BridgeError.offline }
        let signature = try sign(Proof.session(host: host, device: device, nonce: nonce))
        return try await post("app/session", SessionBody(device: device, nonce: nonce, signature: signature))
    }
}
