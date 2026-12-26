import CryptoKit
import Foundation

/// Decides who may reach the bridge. Two independent checks are required:
/// the request must come through Tailscale Serve as this Mac's own Tailscale
/// user, and it must carry a token this Mac issued.
///
/// The web page gets its token when it pairs. The iPhone app instead registers
/// a public key, and signs a fresh challenge with Face ID for each session.
///
/// Tokens are never stored. Phones are only remembered across restarts if the
/// owner turns that on, because another program running as the same user might
/// be able to replace the saved list.
final class Gate: @unchecked Sendable {
    struct Device: Equatable {
        let id: UUID
        let name: String
        let paired: Date
        var seen: Date
    }
    struct Owner: Equatable {
        let host: String
        let login: String
    }
    /// An iPhone app that proved it holds the private half of `key`.
    struct Phone: Codable, Equatable {
        let id: UUID
        let name: String
        let key: Data
        let paired: Date
        /// Missing in lists saved by older versions.
        var seen: Date?
        var last: Date { seen ?? paired }
    }
    private struct Session {
        let phone: UUID
        let started: Date
        var seen: Date
    }
    enum Pairing: Equatable { case token(String), refused(String) }

    static let codeLife: TimeInterval = 300
    static let idleLimit: TimeInterval = 7 * 24 * 3600
    static let maxAttempts = 5
    static let maxDevices = 5
    static let nonceLife: TimeInterval = 60
    static let sessionIdle: TimeInterval = 10 * 60
    static let sessionLimit: TimeInterval = 12 * 3600
    /// Pairing and signing attempts allowed in any minute, from everyone together.
    static let attemptsPerMinute = 20
    static let wrongCode = "That code is wrong or expired. Get a new one from Remote on your Mac."
    static let unknownPhone = "This iPhone isn’t paired with your Mac any more. Scan a new code to pair it."
    // No 0/O, 1/I/L or U. 30 symbols, 8 characters is about 39 bits.
    static let alphabet = Array("ABCDEFGHJKMNPQRSTVWXYZ23456789")

    let demo: Bool
    private let lock = NSLock()
    private var currentOwner: Owner?
    private var code: (value: String, expiry: Date, attempts: Int)?
    private var devices: [Data: Device] = [:]
    private var phones: [UUID: Phone] = [:]
    private var sessions: [Data: Session] = [:]
    /// Challenges are signed instead of stored, so asking for many cannot push one out.
    private let nonceKey = SymmetricKey(size: .bits256)
    private var used: [String: Date] = [:]
    private var attempts: [Date] = []
    private var webAllowed = true
    /// Called with the full list, outside the lock, whenever a phone joins or leaves.
    var changed: (@Sendable ([Phone]) -> Void)?

    init(demo: Bool = false) { self.demo = demo }

    var owner: Owner? {
        get { lock.withLock { currentOwner } }
        set { lock.withLock { currentOwner = newValue } }
    }
    var paired: [Device] {
        lock.withLock {
            let apps = phones.values.map { phone in
                Device(id: phone.id, name: phone.name, paired: phone.paired, seen: phone.last)
            }
            return (Array(devices.values) + apps).sorted { $0.paired < $1.paired }
        }
    }
    var registered: [Phone] { lock.withLock { phones.values.sorted { $0.paired < $1.paired } } }
    /// Only for phones the owner chose to remember. Anything malformed is dropped.
    func restore(_ saved: [Phone]) {
        lock.withLock {
            for phone in saved.prefix(Self.maxDevices)
            where (try? P256.Signing.PublicKey(x963Representation: phone.key)) != nil { phones[phone.id] = phone }
        }
    }
    var allowsWeb: Bool {
        get { lock.withLock { webAllowed } }
        set { lock.withLock { webAllowed = newValue; if !newValue { devices = [:] } } }
    }

    // MARK: Who is asking

    /// Returns a refusal, or nil when the request came from the owner over Tailscale.
    func refusal(headers: [(String, String)]) -> String? {
        if demo { return nil }
        func values(_ name: String) -> [String] {
            headers.filter { $0.0.lowercased() == name }.map(\.1)
        }
        guard let owner else { return "Connect Tailscale in Remote on your Mac." }
        // Funnel is public internet traffic. Serve removes forged identity headers.
        guard values("tailscale-funnel-request").isEmpty else { return "Public access is not allowed." }
        let hosts = values("host")
        guard hosts.count == 1, Self.name(hosts[0]) == owner.host.lowercased() else {
            return "Open the private address shown by Remote on your Mac."
        }
        let logins = values("tailscale-user-login")
        guard logins.count == 1, logins[0].lowercased() == owner.login.lowercased() else {
            return "Sign in to Tailscale with the same account as this Mac."
        }
        let origins = values("origin")
        guard origins.isEmpty || origins == ["https://" + hosts[0]] else { return "Request came from another site." }
        return nil
    }

    private static func name(_ host: String) -> String {
        String(host.split(separator: ":", maxSplits: 1).first ?? "").lowercased()
    }

    // MARK: Pairing

    /// A new code replaces the last one, so only the code on screen ever works.
    func newCode(now: Date = Date()) -> String {
        var random = SystemRandomNumberGenerator()
        let value = String((0..<8).map { _ in Self.alphabet.randomElement(using: &random)! })
        lock.withLock { code = (value, now.addingTimeInterval(Self.codeLife), 0) }
        return value
    }
    func clearCode() { lock.withLock { code = nil } }
    func codeIsLive(now: Date = Date()) -> Bool {
        lock.withLock { code.map { now < $0.expiry } ?? false }
    }

    /// Uses up the code if it matches. Call with the lock held.
    private func redeem(_ clean: String, _ now: Date, keep: Bool = false) -> Bool {
        if demo { return clean == "DEMO" }
        guard var pending = code, now < pending.expiry else {
            code = nil
            return false
        }
        guard Self.same(clean, pending.value) else {
            pending.attempts += 1
            code = pending.attempts >= Self.maxAttempts ? nil : pending
            return false
        }
        if !keep { code = nil }
        return true
    }
    /// Call with the lock held.
    private func throttled(_ now: Date) -> Bool {
        attempts.removeAll { now.timeIntervalSince($0) >= 60 }
        guard attempts.count < Self.attemptsPerMinute else { return true }
        attempts.append(now)
        return false
    }
    private var full: Bool { devices.count + phones.count >= Self.maxDevices }
    private static let busy = "Too many tries. Wait a minute, then try again."
    private static let crowded = "Remove a paired phone on your Mac first."

    private static func label(_ name: String, _ fallback: String) -> String {
        let label = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            .map(Character.init).prefix(30))
        return label.isEmpty ? fallback : label
    }
    private static func secret() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { bytes in bytes.map { String(format: "%02x", $0) }.joined() }
    }

    /// Pairs the web page.
    func pair(code typed: String, name: String, now: Date = Date()) -> Pairing {
        lock.withLock {
            guard webAllowed else { return .refused("The web page is turned off. Use the iPhone app.") }
            guard !throttled(now) else { return .refused(Self.busy) }
            prune(now)
            // With no room left, a correct code stays usable for after one is removed.
            guard redeem(Proof.clean(code: typed), now, keep: full) else { return .refused(Self.wrongCode) }
            if demo { return .token("demo") }
            guard !full else { return .refused(Self.crowded) }
            let token = Self.secret()
            devices[Self.digest(token)] = Device(id: UUID(), name: Self.label(name, "Web page"), paired: now, seen: now)
            return .token(token)
        }
    }

    // MARK: iPhone app

    /// The name in each signature, so one made for this Mac is useless on another.
    private var host: String? { demo ? "127.0.0.1" : currentOwner?.host.lowercased() }

    private static func verify(_ signature: Data, _ message: Data, _ key: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: key),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(signature, for: message)
    }

    /// Registers a phone's public key. Returns its ID, which is not a secret.
    func register(code typed: String, name: String, key: Data, signature: Data, now: Date = Date()) -> Pairing {
        var list: [Phone]?
        let result = lock.withLock { () -> Pairing in
            guard !throttled(now) else { return .refused(Self.busy) }
            let clean = Proof.clean(code: typed)
            guard let host, Self.verify(signature, Proof.pairing(host: host, key: key, code: clean), key) else {
                return .refused("This iPhone couldn’t prove its key. Try again.")
            }
            prune(now)
            // Pairing the same key again replaces the old entry.
            let old = phones.values.filter { $0.key == key }
            let room = !full || !old.isEmpty
            guard redeem(clean, now, keep: !room) else { return .refused(Self.wrongCode) }
            guard room else { return .refused(Self.crowded) }
            for phone in old { drop(phone.id) }
            let phone = Phone(id: UUID(), name: Self.label(name, "iPhone"), key: key, paired: now)
            phones[phone.id] = phone
            list = Array(phones.values)
            return .token(phone.id.uuidString)
        }
        if let list { changed?(list) }
        return result
    }

    func challenge(now: Date = Date()) -> String {
        // 8 random bytes, 8 bytes of time, then 16 bytes proving this Mac made it.
        let time = UInt64(max(0, now.timeIntervalSince1970) * 1000)
        let start = String(Self.secret().prefix(16)) + String(format: "%016llx", time)
        return start + seal(start)
    }
    private func seal(_ start: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(start.utf8), using: nonceKey).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
    /// Uses up a challenge. Call with the lock held. `open` is limited per minute, so `used` stays small.
    private func spend(_ nonce: String, _ now: Date) -> Bool {
        used = used.filter { now < $0.value }
        let start = String(nonce.prefix(32))
        guard nonce.utf8.count == 64, Self.same(String(nonce.suffix(32)), seal(start)), used[nonce] == nil,
              let time = UInt64(start.suffix(16), radix: 16) else { return false }
        let made = Date(timeIntervalSince1970: Double(time) / 1000), expiry = made.addingTimeInterval(Self.nonceLife)
        guard now < expiry, now.timeIntervalSince(made) > -1 else { return false }
        used[nonce] = expiry
        return true
    }

    /// Starts a session. The nonce is used up whether or not the signature is good.
    func open(phone id: UUID, nonce: String, signature: Data, now: Date = Date()) -> Pairing {
        var list: [Phone]?
        let result = lock.withLock { () -> Pairing in
            guard !throttled(now) else { return .refused(Self.busy) }
            guard spend(nonce, now) else { return .refused("That took too long. Try again.") }
            prune(now)
            guard let phone = phones[id], let host,
                  Self.verify(signature, Proof.session(host: host, device: id, nonce: nonce), phone.key) else {
                return .refused(Self.unknownPhone)
            }
            // One session per phone, so an older token stops working.
            sessions = sessions.filter { $0.value.phone != id }
            let token = Self.secret()
            sessions[Self.digest(token)] = Session(phone: id, started: now, seen: now)
            // The saved list only needs the day, not every use.
            if now.timeIntervalSince(phone.last) > 24 * 3600 {
                phones[id]?.seen = now
                list = Array(phones.values)
            }
            return .token(token)
        }
        if let list { changed?(list) }
        return result
    }

    /// Looking tokens up by digest avoids comparing the secret itself.
    func device(authorization: [String], now: Date = Date()) -> UUID? {
        guard authorization.count == 1, authorization[0].hasPrefix("Bearer ") else { return nil }
        let token = String(authorization[0].dropFirst(7))
        if demo, token == "demo" { return Self.demoID }
        return lock.withLock {
            prune(now)
            let key = Self.digest(token)
            if let session = sessions[key] {
                sessions[key]?.seen = now
                return session.phone
            }
            devices[key]?.seen = now
            return devices[key]?.id
        }
    }
    static let demoID = UUID()

    func isPaired(_ id: UUID) -> Bool {
        (demo && id == Self.demoID) ||
            lock.withLock { phones[id] != nil || devices.values.contains { $0.id == id } }
    }
    /// Call with the lock held.
    private func drop(_ id: UUID) {
        devices = devices.filter { $0.value.id != id }
        phones[id] = nil
        sessions = sessions.filter { $0.value.phone != id }
    }
    func remove(_ id: UUID) {
        let list = lock.withLock { () -> [Phone] in
            drop(id)
            return Array(phones.values)
        }
        changed?(list)
    }
    /// Ends the phone's session but keeps it paired, for when the app locks.
    func end(_ id: UUID) { lock.withLock { sessions = sessions.filter { $0.value.phone != id } } }

    private func prune(_ now: Date) {
        devices = devices.filter { now.timeIntervalSince($0.value.seen) < Self.idleLimit }
        sessions = sessions.filter {
            now.timeIntervalSince($0.value.seen) < Self.sessionIdle && now.timeIntervalSince($0.value.started) < Self.sessionLimit
        }
        // A day is added because `seen` is only updated once a day.
        phones = phones.filter { now.timeIntervalSince($0.value.last) < Self.idleLimit + 24 * 3600 }
    }
    private static func digest(_ token: String) -> Data { Data(SHA256.hash(data: Data(token.utf8))) }
    private static func same(_ a: String, _ b: String) -> Bool { digest(a) == digest(b) }
}
