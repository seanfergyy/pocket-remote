import LocalAuthentication
import SwiftUI
import UIKit

/// Control of this iPhone: what is set up, the task in progress, and the questions only the owner can answer.
@MainActor @Observable final class Phone: Desk {
    enum Helping { case unknown, off, unpaired, ready }
    enum Question: Identifiable, Equatable {
        case app(String), approval(Approval), words(String)
        var id: String {
            switch self { case .app(let app): "app " + app; case .approval(let approval): "approval \(approval)"; case .words(let words): "words " + words }
        }
    }

    // MARK: Settings. None of this comes from a conversation.

    private(set) var on = Helper.available && UserDefaults.standard.bool(forKey: "phone.on")
    var model = Model(rawValue: UserDefaults.standard.string(forKey: "phone.model") ?? "") ?? .haiku {
        // Another model cannot continue the first one's notes.
        didSet { UserDefaults.standard.set(model.rawValue, forKey: "phone.model"); if model != oldValue { history = History() } }
    }
    private(set) var rules: AppRules = Phone.load("phone.apps") ?? AppRules() { didSet { Self.save(rules, "phone.apps") } }
    private(set) var budget: Budget = Phone.load("phone.budget") ?? Budget() { didSet { Self.save(budget, "phone.budget") } }
    private(set) var hasKey = Locker.claude.load() != nil
    private(set) var helping = Helping.unknown
    /// Shown while pairing, to compare with the helper's notification.
    private(set) var fingerprint: String?
    /// Why setting up did not work.
    var problem: String?
    /// Sensitive apps that came up while the app was open.
    private(set) var wanted: Set<String> = []

    private static func load<T: Decodable>(_ key: String) -> T? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    private static func save<T: Encodable>(_ value: T, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }

    // MARK: The task

    private(set) var request: String?
    struct Step { let text: String; var missed = false }
    private(set) var steps: [Step] = []
    private(set) var working = false
    private(set) var answer: String?
    /// True if `answer` says why it stopped.
    private(set) var stopped = false
    /// The owner opened this app in the middle of a task.
    private(set) var paused = false
    private(set) var question: Question?

    private var history = History()
    private var task: Task<Void, Never>?
    private var once: Set<String> = []
    private var reply: ((String?) -> Void)?
    private let alive = Keepalive()
    private let mouth = Mouth()
    private var me: String { Bundle.main.bundleIdentifier ?? "" }

    /// What stands between here and a first request, one thing at a time.
    enum Need { case unavailable, on, key, helper, pairing }
    var need: Need? { !Helper.available ? .unavailable : !on ? .on : !hasKey ? .key : helping == .off ? .helper : helping == .unpaired ? .pairing : nil }

    func start(_ text: String, spoken: Bool, before: @escaping () async -> Void) {
        guard !working, need == nil else { return }
        request = text
        steps = []
        answer = nil
        stopped = false
        once = []
        working = true
        mouth.hush()
        alive.begin(text) { [weak self] in self?.stop() }
        task = Task {
            // The Mac session ends first, so nothing on this iPhone can reach the Mac through this app.
            await before()
            await work(text, spoken: spoken)
        }
    }

    private func work(_ text: String, spoken: Bool) async {
        guard let key = Locker.claude.load().map({ String(decoding: $0, as: UTF8.self) }), let secret = Locker.helper.load() else {
            return end("Unlock this iPhone and try again.", failed: true)
        }
        let english = Locale.preferredLanguages.first?.hasPrefix("en") ?? false
        let worker = Worker(hands: Helper(key: secret), brain: Claude(key: key, model: model), desk: self, model: model, history: history, me: me, policy: Policy(english: english))
        do {
            let outcome = try await worker.run(text)
            history = worker.history
            if !outcome.stay { await worker.front() }
            end(outcome.answer)
            if spoken, !outcome.stay {
                // The app may still be sliding in.
                for _ in 0..<20 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
                if UIApplication.shared.applicationState == .active { mouth.say(outcome.answer) }
            }
        } catch {
            history = worker.history
            if Task.isCancelled || error is CancellationError { return end("Stopped.", failed: true) }
            await worker.front()
            end((error as? Halt)?.message ?? "Something went wrong, so I stopped.", failed: true)
            await check()
        }
    }
    private func end(_ text: String, failed: Bool = false) {
        guard working else { return }
        answer = text
        stopped = failed
        working = false
        paused = false
        settle(nil)
        alive.finish(!failed)
    }

    /// Ends the task at once. Nothing more is done on the phone, even if an answer is still on its way.
    func stop() {
        guard working else { return }
        task?.cancel()
        settle(nil)
        end("Stopped.", failed: true)
    }
    func fresh() {
        stop()
        mouth.hush()
        history = History()
        request = nil
        answer = nil
        steps = []
        stopped = false
    }

    // MARK: Questions

    private func ask(_ question: Question) async -> String? {
        guard working, !Task.isCancelled else { return nil }
        settle(nil)
        return await withCheckedContinuation { next in
            reply = { next.resume(returning: $0) }
            self.question = question
        }
    }
    /// Nil is always a no.
    func settle(_ text: String?) {
        let reply = reply
        self.reply = nil
        question = nil
        paused = false
        reply?(text)
    }

    func doing(_ step: String) {
        steps.append(Step(text: step))
        alive.step(step)
    }
    func missed() { if !steps.isEmpty { steps[steps.count - 1].missed = true } }
    func isAllowed(_ app: String) -> Bool { rules.answer(app, once: once) == .yes }
    func mayUse(_ app: String) async -> Bool {
        switch rules.answer(app, once: once) {
        case .yes: return true
        case .never: return false
        case .off:
            wanted.insert(app)
            return false
        case .ask:
            alive.step("Waiting for you")
            switch await ask(.app(app)) {
            case "always": rules.always.insert(app); return true
            case "once": once.insert(app); return true
            default: return false
            }
        }
    }
    func approve(_ approval: Approval) async -> Bool {
        alive.step("Waiting for you")
        return await ask(.approval(approval)) == "yes"
    }
    func answer(_ question: String) async -> String? {
        alive.step("Waiting for you")
        return await ask(.words(question))
    }
    func goOn() async -> Bool {
        guard working, !Task.isCancelled else { return false }
        settle(nil)
        return await withCheckedContinuation { next in
            reply = { next.resume(returning: $0 == "yes") }
            paused = true
        }
    }
    func charged(_ cost: Int) { budget.add(cost) }
    func canSpend(_ cost: Int) -> Bool { budget.allows(cost) }

    // MARK: Setting up

    private static func isOwner(_ reason: String) async -> Bool {
        let context = LAContext()
        #if DEBUG && targetEnvironment(simulator)
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return true }
        #endif
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
    func turn(on wanted: Bool) async {
        guard Helper.available || !wanted else { return }
        if !wanted { stop() } else if !(await Self.isOwner("Let Skydive Remote control this iPhone.")) { return }
        on = wanted
        UserDefaults.standard.set(wanted, forKey: "phone.on")
        if wanted { await check() } else { Locker.helper.clear(); helping = .unknown }
    }
    func unlock(_ app: String, _ wanted: Bool) async {
        guard wanted else { rules.unlocked.remove(app); rules.always.remove(app); return }
        if await Self.isOwner("Let Skydive Remote use \(Apps.name(app)).") { rules.unlocked.insert(app) }
    }
    func forget(_ app: String) { rules.always.remove(app) }
    func limit(_ dollars: Int) { budget.limit = dollars * 1_000_000 }
    func save(key: String) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { return problem = "That doesn’t look like an API key." }
        hasKey = Locker.claude.save(Data(key.utf8))
        problem = hasKey ? nil : "Set a passcode on this iPhone first. It protects the key."
    }
    func removeKey() { stop(); Locker.claude.clear(); hasKey = false }

    /// Looks whether the helper is there.
    func check() async {
        guard on, !working else { return }
        guard await Helper.isRunning() else { return helping = .off }
        guard let key = Locker.helper.load() else { return helping = .unpaired }
        do { _ = try await Helper(key: key).call("is_locked", [:]); helping = .ready; problem = nil } catch HelperError.unpaired {
            // The saved key stays. Only a new pairing replaces it.
            helping = .unpaired
        } catch HelperError.impostor { helping = .unpaired; problem = "Something other than the helper answered. Restart this iPhone, then connect again."
        } catch HelperError.notRunning { helping = .off } catch { helping = .ready }
    }
    func startHelper() async {
        problem = nil
        guard let link = Helper.link else { return }
        if !(await UIApplication.shared.open(link)) { problem = "The helper isn’t installed on this iPhone yet." }
    }
    /// The next step if starting the helper didn't help.
    static let restarted = "After a restart, connect this iPhone to your Mac with a cable once, then start the helper again."

    func connect() async {
        guard on, fingerprint == nil else { return }
        problem = nil
        defer { fingerprint = nil }
        do {
            let key = try await Helper.pair { print in await MainActor.run { self.fingerprint = print } }
            guard Locker.helper.save(key) else { return problem = "Set a passcode on this iPhone first. It protects the connection." }
            helping = .ready
        } catch HelperError.denied { problem = "You chose not to allow it."
        } catch HelperError.busy { problem = "The helper is busy. Wait half a minute, then try again."
        } catch HelperError.notRunning { helping = .off } catch { problem = "The helper didn’t answer. Try again." }
    }
}
