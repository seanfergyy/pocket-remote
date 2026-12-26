import LocalAuthentication
import SwiftUI
import UIKit

@MainActor @Observable
final class Remote {
    enum Stage { case pairing, locked, ready }
    enum Link: Equatable { case connecting, live, problem(Problem) }

    private(set) var stage: Stage
    private(set) var link = Link.connecting
    private(set) var image: UIImage?
    private(set) var busy = false
    /// Why pairing or unlocking did not work.
    private(set) var problem: Problem?
    var notice: String?
    var controlling = false

    private var pairing: Pairing?
    /// The paired Mac's address, to show in Settings.
    var mac: String? { pairing?.address.host() }
    /// False while the iPhone side is showing.
    var showing = true { didSet { if showing != oldValue, stage == .ready, !away { showing ? watch() : rest() } } }
    private var bridge: Bridge?
    private var frames: Task<Void, Never>?
    private var tail: Task<Bool, Never>?
    private var scroll: InputEvent?
    private var scrolling = false
    private var left: ContinuousClock.Instant?
    /// True while the app is in the background.
    private var away = false
    /// Face ID appears by itself once each time the app is opened, never again after a cancel.
    private var mayAsk = true
    /// A request whose answer never arrived. Sending it again must not run it twice.
    private var unsure: (text: String, id: UUID, at: ContinuousClock.Instant)?
    /// What was last asked, and what the Mac said.
    private(set) var request: String?
    private(set) var reply: String?
    private(set) var asking = false
    /// Coming back sooner than this does not ask for Face ID again.
    private static let grace: Duration = .seconds(120)
    /// A tap or key that waited longer than this could land on a different screen.
    private static let fresh: Duration = .seconds(2)

    init() {
        let saved = Vault.load()
        stage = saved == nil ? .pairing : .locked
        pairing = saved
    }

    // MARK: Pairing and unlocking

    private static func context() -> LAContext {
        let context = LAContext()
        context.localizedReason = "Connect to your Mac."
        // Pairing and its first session share this one context, so one check covers both.
        return context
    }

    /// Runs the signing off the main thread, because it waits for Face ID.
    private static func session(_ pairing: Pairing, _ context: LAContext) async throws -> String {
        let bridge = Bridge(address: pairing.address)
        defer { bridge.close() }
        let key = PhoneKey(sealed: pairing.sealed)
        return try await Task.detached {
            try await bridge.open(host: pairing.address.host() ?? "", device: pairing.device) { try key.sign($0, context) }
        }.value
    }

    func pair(_ address: Address, code: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        // Check first, so a one-time code is not used up for nothing.
        guard PhoneKey.ready else {
            problem = Problem("Set a passcode first", "Open iPhone Settings, then Face ID & Passcode. It protects access to your Mac.", "lock.iphone")
            return
        }
        let context = Self.context()
        defer { context.invalidate() }
        do {
            let key = try PhoneKey.make()
            let bridge = Bridge(address: address.url)
            defer { bridge.close() }
            let device = try await Task.detached {
                try await bridge.pair(host: address.host, code: code, name: "iPhone app", key: key.publicKey()) { try key.sign($0, context) }
            }.value
            let made = Pairing(address: address.url, device: device, sealed: key.sealed)
            try Vault.save(made)
            pairing = made
            stage = .locked
            begin(try await Self.session(made, context))
        } catch { explain(error) }
    }

    /// Asks for Face ID without a tap, but only once each time the app is opened.
    func greet() async {
        guard mayAsk, !away, showing else { return }
        mayAsk = false
        await unlock()
    }

    func unlock() async {
        mayAsk = false
        guard stage == .locked, !busy, let pairing else { return }
        busy = true
        defer { busy = false }
        problem = nil
        let context = Self.context()
        defer { context.invalidate() }
        do { begin(try await Self.session(pairing, context)) } catch { explain(error) }
    }

    private func explain(_ error: Error) {
        if let error = error as? BridgeError {
            if error.reason == "unpaired" { return forget(Problem(error)) }
            problem = Problem(error)
        } else if error is Vault.Failure {
            problem = Problem("Couldn’t save the pairing", "Remove this iPhone in Remote on your Mac, then scan a new code.", "exclamationmark.circle")
        } else if let error = error as? LAError, [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            // Nothing went wrong. The Unlock button is still there.
        } else {
            problem = Problem("Couldn’t confirm it’s you", "Try Face ID again, or use your passcode.", "faceid")
        }
    }

    private func begin(_ token: String) {
        guard let pairing else { return }
        bridge = Bridge(address: pairing.address, token: token)
        notice = nil
        stage = .ready
        // Face ID can finish after the app was left. Coming back decides what happens next.
        if !away, showing { watch() }
    }

    /// Drops the token and picture from memory, and tells the Mac to end the session.
    private func stop(tell: Bool = true) {
        frames?.cancel(); frames = nil
        drop()
        unsure = nil
        request = nil
        reply = nil
        if let bridge {
            Task {
                if tell { _ = try? await bridge.post("app/end") }
                bridge.close()
            }
        }
        bridge = nil
        image = nil
        controlling = false
        link = .connecting
    }
    /// Forgets taps and keys still waiting to be sent.
    private func drop() {
        tail?.cancel(); tail = nil
        scroll = nil
    }
    /// Ends the Mac session and waits for the Mac to hear it, for when this iPhone is about to be controlled.
    func end() async {
        guard let bridge else { return lock() }
        self.bridge = nil
        lock()
        _ = try? await bridge.post("app/end")
        bridge.close()
    }
    /// Clears the last request from the screen.
    func fresh() { request = nil; reply = nil; notice = nil }
    func lock() {
        stop()
        problem = nil
        stage = pairing == nil ? .pairing : .locked
    }
    private func forget(_ why: Problem? = nil) {
        stop(tell: false)
        Vault.clear()
        pairing = nil
        stage = .pairing
        problem = why
    }
    func unpair() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var told = false
        if let bridge { told = (try? await bridge.post("unpair")) != nil }
        forget(told ? nil : Problem("Removed from this iPhone", "Your Mac didn’t answer. In Remote on your Mac, choose Remove next to this iPhone too.", "iphone.slash"))
    }

    func phase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            away = true
            mayAsk = true
            left = .now
            drop()
            guard stage == .ready else { return }
            frames?.cancel(); frames = nil
            image = nil
            controlling = false
            link = .connecting
        case .active:
            away = false
            if let left, stage == .ready {
                if ContinuousClock.now - left > Self.grace { lock() } else if showing { watch() }
            }
            left = nil
        default: break
        }
    }

    // MARK: Screen

    /// Returns true if the error ended the session.
    private func ended(_ error: BridgeError) -> Bool {
        guard error.status == 401 else { return false }
        if error.reason == "unpaired" { forget(Problem(error)) } else if error.reason == "session" {
            stop(tell: false)
            stage = .locked
            mayAsk = true
        } else { return false }
        return true
    }

    /// Stops asking for pictures while the Mac isn't being shown. The session stays.
    func rest() {
        frames?.cancel(); frames = nil
        drop()
        image = nil
        controlling = false
        link = .connecting
    }

    func watch() {
        frames?.cancel()
        guard let bridge else { return }
        if image == nil { link = .connecting }
        frames = Task { [weak self] in
            while !Task.isCancelled {
                var pause = 80
                do {
                    let data = try await bridge.frame()
                    guard let raw = UIImage(data: data), raw.size.width * raw.size.height <= 40_000_000,
                          let picture = await raw.byPreparingForDisplay() else { throw BridgeError.offline }
                    guard !Task.isCancelled, let self else { return }
                    self.image = picture
                    if self.link != .live { self.link = .live }
                } catch let error as BridgeError {
                    guard !Task.isCancelled, let self, !self.ended(error) else { return }
                    if error.status == 429 { pause = 250 } else {
                        self.image = nil
                        self.controlling = false
                        let problem = Problem(error)
                        if self.link != .problem(problem) { self.link = .problem(problem) }
                        pause = 2500
                    }
                } catch { return }
                try? await Task.sleep(for: .milliseconds(pause))
            }
        }
    }

    // MARK: Commands

    private func report(_ error: Error) {
        guard let error = error as? BridgeError, !ended(error) else { return }
        let problem = Problem(error)
        notice = error.reason?.isEmpty == false || error == .offline ? problem.title + ". " + problem.fix : problem.fix
    }

    func ask(_ text: String) async -> Bool {
        guard let bridge, !asking else { return false }
        asking = true
        defer { asking = false }
        var id = UUID()
        if let unsure, unsure.text == text, ContinuousClock.now - unsure.at < .seconds(100) { id = unsure.id }
        unsure = nil
        request = text
        reply = nil
        do {
            reply = try await bridge.post("command", ["instruction": text, "id": id.uuidString])
            return true
        } catch {
            if error as? BridgeError == .offline { unsure = (text, id, .now) }
            report(error)
            if stage == .ready { reply = "Not confirmed." }
            return false
        }
    }

    func stopSkydive() async {
        guard let bridge else { return }
        unsure = nil
        notice = "Stopping…"
        do { notice = try await bridge.post("stop") } catch {
            report(error)
            if stage == .ready, notice?.hasPrefix("Stop not confirmed") != true { notice = "Stop not confirmed. " + (notice ?? "Check your Mac.") }
        }
    }

    /// Sends events one at a time, in the order they were made.
    @discardableResult
    func input(_ event: InputEvent) async -> Bool {
        guard let bridge else { return false }
        let previous = tail, made = ContinuousClock.now
        let job = Task { () -> Bool in
            _ = await previous?.value
            for attempt in 0..<9 {
                guard !Task.isCancelled, self.bridge === bridge else { return false }
                guard ContinuousClock.now - made < Self.fresh else {
                    self.notice = "The connection was slow, so that wasn’t sent. Try again."
                    return false
                }
                do {
                    try await bridge.post("input", event)
                    return true
                } catch {
                    // 429 means the Mac did not run this one, so repeating it is safe.
                    if attempt < 8, (error as? BridgeError)?.status == 429 {
                        try? await Task.sleep(for: .milliseconds(60))
                        continue
                    }
                    if Task.isCancelled { return false }
                    self.report(error)
                    if let reason = (error as? BridgeError)?.reason, ["control", "accessibility"].contains(reason) { self.controlling = false }
                    return false
                }
            }
            return false
        }
        tail = job
        return await job.value
    }

    /// Merges movement while a request is in flight, so a slow link never builds a backlog.
    func scroll(at point: CGPoint, by delta: CGSize) {
        guard delta != .zero else { return }
        func clamp(_ value: Double) -> Double { max(-2000, min(2000, value.rounded())) }
        var next = scroll ?? InputEvent(type: "scroll", x: point.x, y: point.y, dx: 0, dy: 0)
        next.dx = clamp((next.dx ?? 0) + delta.width)
        next.dy = clamp((next.dy ?? 0) + delta.height)
        scroll = next
        guard !scrolling else { return }
        scrolling = true
        Task {
            while let event = scroll {
                scroll = nil
                if await !input(event) { scroll = nil }
            }
            scrolling = false
        }
    }
}
