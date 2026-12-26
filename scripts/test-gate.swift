import CryptoKit
import Foundation

@main
struct GateTests {
    static func main() throws {
        let owner = Gate.Owner(host: "mac.tail1.ts.net", login: "me@example.com")
        let gate = Gate()
        func ask(_ host: String = "mac.tail1.ts.net:8443", login: String? = "me@example.com",
                 _ extra: [(String, String)] = []) -> Bool {
            var headers = [("Host", host)] + extra
            if let login { headers.append(("Tailscale-User-Login", login)) }
            return gate.refusal(headers: headers) == nil
        }
        precondition(!ask(), "no owner must refuse everyone")
        gate.owner = owner
        precondition(ask())
        precondition(ask("MAC.tail1.ts.net", login: "Me@Example.com"))
        precondition(!ask(login: "other@example.com"), "another tailnet user")
        precondition(!ask(login: nil), "tagged device, funnel or direct loopback")
        precondition(!ask("127.0.0.1:8787"), "direct local request")
        precondition(!ask("evil.example"), "DNS rebinding")
        precondition(!ask("mac.tail1.ts.net.evil.example"))
        precondition(!ask("demo.trycloudflare.com"), "public tunnel")
        precondition(!ask("", login: nil))
        precondition(!ask("mac.tail1.ts.net:8443", [("Tailscale-Funnel-Request", "?1")]), "funnel")
        precondition(!ask("mac.tail1.ts.net:8443", [("Tailscale-User-Login", "other@example.com")]), "two logins")
        precondition(!ask("mac.tail1.ts.net:8443", [("Host", "evil.example")]), "two hosts")
        precondition(ask("mac.tail1.ts.net:8443", [("Origin", "https://mac.tail1.ts.net:8443")]))
        precondition(!ask("mac.tail1.ts.net:8443", [("Origin", "https://mac.tail1.ts.net:9000")]), "other port")
        precondition(!ask("mac.tail1.ts.net:8443", [("Origin", "null")]))

        let now = Date()
        func token(_ result: Gate.Pairing) -> String? {
            if case .token(let value) = result { return value }
            return nil
        }
        precondition(token(gate.pair(code: "", name: "x")) == nil, "no code on screen")
        var code = gate.newCode(now: now)
        precondition(code.count == 8 && code.allSatisfy { Gate.alphabet.contains($0) })
        let typed = code.prefix(4).lowercased() + "-" + code.suffix(4) + " "
        let first = token(gate.pair(code: typed, name: "Phone\n\u{0}" + String(repeating: "x", count: 90), now: now))!
        precondition(first.count == 64)
        precondition(token(gate.pair(code: code, name: "x", now: now)) == nil, "codes work once")
        precondition(gate.paired.count == 1 && gate.paired[0].name.count == 30)
        let id = gate.device(authorization: ["Bearer " + first], now: now)!
        precondition(gate.device(authorization: ["Bearer " + first, "Bearer " + first]) == nil)
        for bad in [first, "Bearer ", "Bearer demo", "bearer " + first] {
            precondition(gate.device(authorization: [bad], now: now) == nil)
        }
        code = gate.newCode(now: now)
        precondition(token(gate.pair(code: code, name: "x", now: now.addingTimeInterval(301))) == nil, "expired")
        code = gate.newCode(now: now)
        for _ in 0..<5 { precondition(token(gate.pair(code: "AAAAAAAA", name: "x", now: now)) == nil) }
        precondition(token(gate.pair(code: code, name: "x", now: now)) == nil, "too many tries")
        let old = gate.newCode(now: now)
        code = gate.newCode(now: now)
        precondition(token(gate.pair(code: old, name: "x", now: now)) == nil, "replaced code")
        let second = token(gate.pair(code: code, name: "", now: now))!
        gate.remove(id)
        precondition(gate.device(authorization: ["Bearer " + first], now: now) == nil && !gate.isPaired(id), "revoked")
        precondition(gate.device(authorization: ["Bearer " + second], now: now) != nil)
        precondition(gate.device(authorization: ["Bearer " + second], now: now.addingTimeInterval(8 * 86400)) == nil, "idle")
        let later = now.addingTimeInterval(120)
        for _ in 0..<5 { precondition(token(gate.pair(code: gate.newCode(now: later), name: "x", now: later)) != nil) }
        precondition(token(gate.pair(code: gate.newCode(), name: "x")) == nil, "device limit")

        // check() is used where a condition can throw, which precondition does not allow.
        func parse(_ text: String) throws -> [String: Any] { try Tailscale.json(Data(text.utf8)) }
        let running = #"{"BackendState":"Running","Self":{"DNSName":"mac.tail1.ts.net.","UserID":123456789012},"User":{"123456789012":{"LoginName":"me@example.com"}}}"#
        check(Tailscale.owner(try parse(running)) == .ready(owner))
        check(Tailscale.owner(try parse(running.replacingOccurrences(of: "Running", with: "Stopped"))) == .signedOut)
        check(Tailscale.owner(try parse(running.replacingOccurrences(of: "\"UserID\"", with: "\"Tags\":[\"tag:x\"],\"UserID\""))) == .tagged)
        precondition((try? parse("not json")) == nil)
        func served(_ proxy: String, _ funnel: Bool = false) throws -> Tailscale.State {
            Tailscale.serving(try parse(#"{"TCP":{"8443":{"HTTPS":true}},"Web":{"mac.tail1.ts.net:8443":{"Handlers":{"/":{"Proxy":"\#(proxy)"}}}},"AllowFunnel":{"mac.tail1.ts.net:8443":\#(funnel)}}"#), owner)
        }
        check(try served("http://127.0.0.1:8787") == .serving(owner))
        check(try served("http://127.0.0.1:3000") == .portTaken)
        check(try served("http://127.0.0.1:8787", true) == .publicFunnel)
        precondition(Tailscale.serving([:], owner) == .ready(owner))
        check(Tailscale.serving(try parse(#"{"TCP":{"8443":{"TCPForward":"x"}}}"#), owner) == .portTaken)
        precondition(Tailscale.consent("visit:\n\n\thttps://login.tailscale.com/f/serve?node=abc\n") != nil)
        precondition(Tailscale.consent("https://login.tailscale.com.evil.example/x http://login.tailscale.com/") == nil)

        // Connect results stay on screen until something really changes.
        let link = Tailscale.State.consent(URL(string: "https://login.tailscale.com/f/serve?node=abc")!)
        precondition(Tailscale.merge(link, .ready(owner), owned: true) == link)
        precondition(Tailscale.merge(.failed("why"), .ready(owner), owned: true) == .failed("why"))
        precondition(Tailscale.merge(.failed("why"), .serving(owner), owned: true) == .serving(owner))
        precondition(Tailscale.merge(link, .signedOut, owned: true) == .signedOut)
        precondition(Tailscale.merge(.serving(owner), .failed("blip"), owned: true) == .serving(owner))
        precondition(Tailscale.merge(.checking, .failed("why"), owned: false) == .failed("why"))
        precondition(Tailscale.merge(.serving(owner), .ready(owner), owned: true) == .ready(owner))
        precondition(Tailscale.merge(.serving(owner), .publicFunnel, owned: true) == .publicFunnel)

        try phones(owner)
        print("Owner checks, pairing codes, revocation, limits and Tailscale parsing passed.")
        print("iPhone key, nonce, session, limit and revocation checks passed.")
    }

    static func phones(_ owner: Gate.Owner) throws {
        // Attempts are limited per minute, so give each group its own time.
        var now = Date()
        func later() { now += 61 }
        func value(_ result: Gate.Pairing) -> String? {
            if case .token(let value) = result { return value }
            return nil
        }
        let gate = Gate()
        let key = P256.Signing.PrivateKey(), other = P256.Signing.PrivateKey()
        func register(_ code: String, by key: P256.Signing.PrivateKey, signer: P256.Signing.PrivateKey? = nil,
                      host: String = "mac.tail1.ts.net", signedCode: String? = nil) throws -> String? {
            let open = key.publicKey.x963Representation
            let proof = Proof.pairing(host: host, key: open, code: Proof.clean(code: signedCode ?? code))
            return value(gate.register(code: code, name: "Phone", key: open,
                                       signature: try (signer ?? key).signature(for: proof).rawRepresentation, now: now))
        }
        func open(_ id: UUID, _ nonce: String, by key: P256.Signing.PrivateKey, host: String = "mac.tail1.ts.net",
                  signed: String? = nil, as claimed: UUID? = nil) throws -> String? {
            let proof = Proof.session(host: host, device: claimed ?? id, nonce: signed ?? nonce)
            return value(gate.open(phone: id, nonce: nonce, signature: try key.signature(for: proof).rawRepresentation, now: now))
        }
        func works(_ token: String) -> Bool { gate.device(authorization: ["Bearer " + token], now: now) != nil }

        var code = gate.newCode(now: now)
        check(try register(code, by: key) == nil, "no owner")
        gate.owner = owner
        check(try register(code, by: key, signer: other) == nil, "someone else's key")
        check(try register(code, by: key, host: "evil.tail1.ts.net") == nil, "signed for another Mac")
        check(try register(code, by: key, signedCode: "AAAAAAAA") == nil, "signed for another code")
        precondition(value(gate.register(code: code, name: "x", key: Data(repeating: 4, count: 65), signature: Data(count: 64), now: now)) == nil)
        check(try register("AAAAAAAA", by: key) == nil, "wrong code")
        let id = UUID(uuidString: try register(code, by: key)!)!
        check(try register(code, by: other) == nil, "codes work once")
        precondition(gate.isPaired(id) && gate.paired.count == 1)

        later()
        var nonce = gate.challenge(now: now)
        check(try open(id, nonce, by: other) == nil, "wrong key")
        check(try open(id, nonce, by: key) == nil, "a failed try uses up the nonce")
        check(try open(id, String(repeating: "0", count: 64), by: key) == nil, "made-up nonce")
        check(try open(id, gate.challenge(now: now), by: key, host: "evil.tail1.ts.net") == nil, "relayed from another Mac")
        check(try open(id, gate.challenge(now: now), by: key, signed: nonce) == nil, "old signature")
        check(try open(id, gate.challenge(now: now), by: key, as: UUID()) == nil, "another device ID")
        check(try open(UUID(), gate.challenge(now: now), by: key) == nil, "unknown phone")
        nonce = gate.challenge(now: now)
        let first = try open(id, nonce, by: key)!
        precondition(first.count == 64 && works(first))
        check(try open(id, nonce, by: key) == nil, "nonce replay")
        nonce = gate.challenge(now: now)
        later()
        check(try open(id, nonce, by: key) == nil, "expired nonce")
        let second = try open(id, gate.challenge(now: now), by: key)!
        precondition(!works(first) && works(second), "a new session replaces the old one")

        // Many other challenges must not push out a real one.
        nonce = gate.challenge(now: now)
        for _ in 0..<500 { _ = gate.challenge(now: now) }
        let kept = try open(id, nonce, by: key)
        check(kept != nil, "a flood of challenges")
        check(try open(id, nonce, by: key) == nil, "still works only once")
        check(try open(id, String(nonce.prefix(63)) + (nonce.hasSuffix("0") ? "1" : "0"), by: key) == nil, "changed nonce")
        check(try open(id, nonce.uppercased(), by: key) == nil, "same nonce written differently")
        check(try open(id, Gate().challenge(now: now), by: key) == nil, "another Mac's nonce")

        now += 599
        precondition(works(kept!), "still in use")
        now += 601
        precondition(!works(kept!) && gate.isPaired(id), "idle session ends, phone stays paired")
        let long = try open(id, gate.challenge(now: now), by: key)!
        for _ in 0..<72 { now += 599; precondition(works(long)) }
        now += 599
        precondition(!works(long), "12 hour limit")
        let ended = try open(id, gate.challenge(now: now), by: key)!
        gate.end(id)
        precondition(!works(ended) && gate.isPaired(id), "locking the app ends the session")

        // Attempts are limited for everyone together.
        later()
        for _ in 0..<Gate.attemptsPerMinute { check(try open(id, gate.challenge(now: now), by: other) == nil) }
        check(try open(id, gate.challenge(now: now), by: key) == nil, "too many tries")
        later()
        let last = try open(id, gate.challenge(now: now), by: key)!

        // Remembering keeps public keys only. Removing a phone reaches the saved list.
        let saved = try JSONEncoder().encode(gate.registered)
        let text = String(decoding: saved, as: UTF8.self)
        precondition(!text.contains(last) && !text.contains(key.rawRepresentation.base64EncodedString()))
        let restarted = Gate()
        restarted.owner = owner
        restarted.restore(try JSONDecoder().decode([Gate.Phone].self, from: saved))
        precondition(restarted.isPaired(id) && restarted.device(authorization: ["Bearer " + last], now: now) == nil, "a restart ends sessions")
        restarted.restore([Gate.Phone(id: UUID(), name: "bad", key: Data([1, 2]), paired: now)])
        precondition(restarted.registered.count == 1)
        final class Box: @unchecked Sendable { var list: [Gate.Phone]? }
        let box = Box()
        gate.changed = { box.list = $0 }
        gate.remove(id)
        precondition(box.list?.isEmpty == true && !works(last) && !gate.isPaired(id), "revoked")
        check(try open(id, gate.challenge(now: now), by: key) == nil, "revoked key")

        // Turning the web page off cuts off phones that used it, but not the app.
        code = gate.newCode(now: now)
        let app = UUID(uuidString: try register(code, by: key)!)!
        let web = value(gate.pair(code: gate.newCode(now: now), name: "Safari", now: now))!
        precondition(works(web))
        gate.allowsWeb = false
        precondition(!works(web) && gate.isPaired(app))
        code = gate.newCode(now: now)
        precondition(value(gate.pair(code: code, name: "Safari", now: now)) == nil)
        check(try register(code, by: other) != nil, "a refused web page does not use up the code")
        precondition(gate.registered.count == 2)
        check(try register(gate.newCode(now: now), by: key) != nil)
        precondition(gate.registered.count == 2 && !gate.isPaired(app), "pairing again replaces the old entry")

        // A correct code is kept when there is no room, and works once a phone leaves.
        later()
        while gate.registered.count < Gate.maxDevices {
            check(try register(gate.newCode(now: now), by: P256.Signing.PrivateKey()) != nil)
        }
        code = gate.newCode(now: now)
        check(try register(code, by: P256.Signing.PrivateKey()) == nil, "no room")
        check(try register(code, by: key) != nil, "a phone already in the list needs no room")
        code = gate.newCode(now: now)
        check(try register(code, by: P256.Signing.PrivateKey()) == nil, "no room")
        gate.remove(gate.registered[0].id)
        check(try register(code, by: P256.Signing.PrivateKey()) != nil, "the code was not used up")
        // Phones that stay away are forgotten. One that comes back is not.
        let away = gate.registered.first { $0.key == key.publicKey.x963Representation }!.id
        for _ in 0..<3 { now += 5 * 24 * 3600; check(try open(away, gate.challenge(now: now), by: key) != nil, "used every five days") }
        now += 9 * 24 * 3600
        check(try open(away, gate.challenge(now: now), by: key) == nil, "unused for over a week")
        precondition(gate.registered.isEmpty)
        // Lists saved by the last version have no `seen`.
        let old = try JSONDecoder().decode([Gate.Phone].self, from: Data("[{\"id\":\"\(UUID())\",\"name\":\"x\",\"key\":\"AA==\",\"paired\":0}]".utf8))
        precondition(old[0].last == old[0].paired)
        // Typing rules.
        for good in ["👨‍👩‍👧 👩‍💻", "می‌خواهم", "co\u{AD}op", "שלום", "plain"] { check(Line.plain(good), good) }
        for bad in ["a\nb", "a\u{0}", "\u{1B}[A", "a\u{2028}b", "a\u{85}b", "\u{202E}gnp", "\u{2066}x", "a\tb"] { check(!Line.plain(bad), "\(bad.debugDescription)") }

        // The saved list survives a round trip through a throwaway Keychain item.
        let memory = Memory(service: "skydive-remote.test." + UUID().uuidString)
        defer { memory.clear() }
        precondition(memory.load().isEmpty && memory.save(restarted.registered) && memory.load() == restarted.registered)
        precondition(memory.save([]) && memory.load().isEmpty)
        memory.clear()
    }
    static func check(_ passed: Bool, _ why: String = "", line: UInt = #line) { precondition(passed, why, line: line) }
}
