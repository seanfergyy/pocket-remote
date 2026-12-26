import CryptoKit
import Foundation

/// Runs the iPhone app's own networking code against `Remote --demo`.
@main
struct AppTests {
    static func main() async throws {
        let base = URL(string: "http://127.0.0.1:\(CommandLine.arguments[1])")!, host = "127.0.0.1"
        let key = P256.Signing.PrivateKey(), other = P256.Signing.PrivateKey(), open = key.publicKey.x963Representation
        func sign(_ key: P256.Signing.PrivateKey) -> (Data) throws -> Data { { try key.signature(for: $0).rawRepresentation } }
        func refused(_ status: Int, _ reason: String, _ work: () async throws -> Void) async -> Bool {
            do { try await work(); return false } catch let error as BridgeError { return error.status == status && error.reason == reason } catch { return false }
        }
        func expect(_ passed: Bool, _ why: String) { precondition(passed, why) }
        let plain = Bridge(address: base)
        expect(await refused(401, "session") { _ = try await plain.frame() }, "no token")
        expect(await refused(401, "refused") { _ = try await plain.pair(host: host, code: "WRONG", name: "x", key: open, sign: sign(key)) }, "wrong code")
        expect(await refused(401, "refused") { _ = try await plain.pair(host: host, code: "DEMO", name: "x", key: open, sign: sign(other)) }, "wrong key")
        expect(await refused(401, "refused") { _ = try await plain.pair(host: "evil", code: "DEMO", name: "x", key: open, sign: sign(key)) }, "wrong host")
        let id = try await plain.pair(host: host, code: "de-mo", name: "Test", key: open, sign: sign(key))
        expect(await refused(401, "unpaired") { _ = try await plain.open(host: host, device: id, sign: sign(other)) }, "session with the wrong key")
        expect(await refused(401, "unpaired") { _ = try await plain.open(host: host, device: UUID(), sign: sign(key)) }, "unknown phone")
        let token = try await plain.open(host: host, device: id, sign: sign(key))
        let live = Bridge(address: base, token: token)
        let frame = try await live.frame()
        expect(frame.starts(with: [0xff, 0xd8]), "frame")
        _ = try await live.post("input", InputEvent(type: "click", x: 0.5, y: 0.5, count: 1))
        _ = try await live.post("input", InputEvent(type: "scroll", x: 0.5, y: 0.5, dx: 0, dy: -40))
        _ = try await live.post("command", ["instruction": "Open Notes"])
        _ = try await live.post("stop")
        // Asking twice with the same ID runs once, and a closed connection fails without crashing.
        let id2 = UUID().uuidString
        let one = try await live.post("command", ["instruction": "Once", "id": id2]), count = try await live.get("status")
        let two = try await live.post("command", ["instruction": "Once", "id": id2]), after = try await live.get("status")
        expect(one == two && count == after, "a repeat runs once")
        let shut = Bridge(address: base, token: token)
        shut.close()
        do { _ = try await shut.frame(); expect(false, "closed") } catch { expect(error as? BridgeError == .offline, "closed") }
        // A reply over the limit is refused while it arrives.
        let wire = Wire(timeout: 5)
        var big = URLRequest(url: base.appendingPathComponent("app.js"))
        big.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do { _ = try await wire.send(big, limit: 100); expect(false, "limit") } catch { expect(error as? Wire.Failure == .tooLarge, "limit") }
        let slow = Task { try await wire.send(big, limit: 1_000_000) }
        slow.cancel()
        do { _ = try await slow.value; expect(false, "cancelled") } catch { expect(error is CancellationError, "cancelled") }
        // Locking ends the session. Unpairing makes the key useless.
        try await live.post("app/end")
        expect(await refused(401, "session") { _ = try await live.frame() }, "ended")
        let again = Bridge(address: base, token: try await plain.open(host: host, device: id, sign: sign(key)))
        try await again.post("unpair")
        expect(await refused(401, "session") { _ = try await again.frame() }, "unpaired")
        expect(await refused(401, "unpaired") { _ = try await plain.open(host: host, device: id, sign: sign(key)) }, "revoked key")
        print("iPhone app pairing, session, lock and unpair checks passed against the Mac server.")
    }
}
