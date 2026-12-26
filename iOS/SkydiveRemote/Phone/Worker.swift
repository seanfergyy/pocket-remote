import Foundation

/// The person's side of a task: what they see, and what only they can decide.
@MainActor protocol Desk: AnyObject {
    func doing(_ step: String)
    /// The step just shown was not done after all.
    func missed()
    func isAllowed(_ app: String) -> Bool
    /// Skydive Remote is already in front when these are asked.
    func mayUse(_ app: String) async -> Bool
    func approve(_ approval: Approval) async -> Bool
    func answer(_ question: String) async -> String?
    /// The person opened Skydive Remote in the middle of a task. True to go on.
    func goOn() async -> Bool
    func charged(_ cost: Int)
    func canSpend(_ cost: Int) -> Bool
}

/// Does one task: asks Claude for a step, checks it, does it, and shows Claude the result.
@MainActor final class Worker {
    struct Outcome: Equatable { let answer: String; let stay: Bool }

    private let hands: Hands, brain: Brain, desk: Desk, model: Model, policy: Policy, me: String
    private let pause: Duration
    private(set) var history: History
    private(set) var limits = Limits()
    private var app: String?
    private var page: Page?
    private var used = 0
    /// Settings screens that need a yes for everything, until the main list is back.
    private var guarded = true
    private var typed: Set<String> = []
    private var active: Duration = .zero
    private var since = ContinuousClock.now

    /// `me` is Skydive Remote's own identifier, to come back to.
    init(hands: Hands, brain: Brain, desk: Desk, model: Model, history: History, me: String, policy: Policy = Policy(), pause: Duration = .milliseconds(600)) {
        (self.hands, self.brain, self.desk, self.model, self.history, self.me, self.policy, self.pause) = (hands, brain, desk, model, history, me, policy, pause)
    }

    func run(_ request: String) async throws -> Outcome {
        history.ask(request)
        since = .now
        while true {
            try Task.checkCancellation()
            if active + (.now - since) > Limits.time { throw Halt("I stopped after 10 minutes.") }
            if let stop = limits.step() { throw Halt(stop) }
            let body = try Claude.body(history, model: model)
            let most = Cost.most(model, prompt: max(used + 4000, body.count / 3))
            guard limits.allows(most) else { throw Halt("I stopped because this task reached its cost limit.") }
            guard desk.canSpend(most) else { throw Halt("This month’s limit is reached. You can raise it in Settings.") }
            let reply: Reply
            do { reply = try await brain.next(body) } catch {
                // The answer may have been made and billed even though it never arrived.
                if error is CancellationError { charge(most) }
                throw error
            }
            charge(Cost.of(reply.usage, model: reply.model.isEmpty ? model.rawValue : reply.model))
            used = Cost.prompt(reply.usage)
            if let stop = Claude.explain(stop: reply.stop) { throw stop }
            history.add(reply)
            guard let step = reply.step else {
                return Outcome(answer: reply.text.isEmpty ? "Done." : reply.text, stay: false)
            }
            try Task.checkCancellation()
            if step.name == "finish" {
                history.result("Done.")
                let summary = (step.input["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return Outcome(answer: summary.isEmpty ? "Done." : summary, stay: step.input["stay_in_app"] as? Bool ?? false)
            }
            shows = false
            do {
                let result = try await perform(step.name, step.input)
                if limits.repeated("\(step.name) \(describe(step.input))", result) { throw Halt("I stopped because the same step kept having no effect.") }
                history.result(result)
            } catch let error as Refused {
                if shows { desk.missed() }
                if limits.repeated("\(step.name) \(describe(step.input))", error.why) { throw Halt("I stopped because the same step kept having no effect.") }
                history.result(error.why, failed: true)
            } catch is HelperError { throw Halt("The helper didn’t answer, so I stopped.") }
        }
    }

    // MARK: Steps

    private var shows = false
    private func doing(_ step: String) { shows = true; desk.doing(step) }

    /// A step that was not done. Claude is told why and can choose another.
    private struct Refused: Error { let why: String; init(_ why: String) { self.why = why } }

    private func charge(_ cost: Int) { limits.add(cost); desk.charged(cost) }
    private func describe(_ input: [String: Any]) -> String {
        guard let id = input["id"] as? Int, let control = page?[id] else { return input.map { "\($0)=\($1)" }.sorted().joined(separator: ",") }
        return control.kind + control.label + (input["text"] as? String ?? "")
    }

    private func perform(_ name: String, _ input: [String: Any]) async throws -> String {
        switch name {
        case "open_app":
            let wanted = input["name"] as? String ?? ""
            var bundle = Apps.bundle(named: wanted)
            if bundle == nil { bundle = Apps.bundle(named: wanted, installed: try await installed()) }
            guard let bundle else { throw Refused("I don’t know an app called that. Ask the person, or use another app.") }
            try await allowed(bundle)
            doing("Open \(Apps.name(bundle))")
            try await open(bundle)
            return try await look().text
        case "read_screen":
            doing("Read the screen")
            return try await shown()
        case "tap":
            guard let effect = (input["effect"] as? String).flatMap(Effect.init) else { throw Refused("Give the tap’s effect.") }
            return try await tap(try control(input), effect)
        case "type":
            guard let text = input["text"] as? String, let submit = input["submit"] as? Bool else { throw Refused("Give the text and whether to submit.") }
            return try await type(text, into: try control(input), submit: submit)
        case "scroll":
            guard let direction = input["direction"] as? String, ["up", "down"].contains(direction) else { throw Refused("Scroll up or down.") }
            doing("Scroll \(direction)")
            // The helper means the way the finger moves.
            try await act("scroll", ["direction": direction == "down" ? "up" : "down"])
            return try await shown()
        case "go_back":
            doing("Go back")
            try await act("swipe", ["x": 2, "y": 400, "direction": "right", "distance": 280])
            return try await shown()
        case "ask_user":
            let question = Page.short(input["question"] as? String ?? "", 300)
            guard !question.isEmpty else { throw Refused("The question was empty.") }
            guard let answer = await waiting({ await self.front(); return await self.desk.answer(question) }) else { throw CancellationError() }
            try await back()
            return "The person answered: " + answer
        default: throw Refused("There is no such tool.")
        }
    }

    private func control(_ input: [String: Any]) throws -> Control {
        guard let page else { throw Refused("Open an app first.") }
        guard let id = input["id"] as? Int, let control = page[id] else { throw Refused("That number isn’t on the newest screen:\n" + page.text) }
        return control
    }

    private func tap(_ chosen: Control, _ effect: Effect) async throws -> String {
        let name = chosen.label.isEmpty ? "a \(chosen.kind.lowercased())" : "“\(Page.short(chosen.label, 40))”"
        let control = try await cleared(chosen) { self.policy.tap($0, on: $1, effect: effect, guarded: self.guarded) }
        doing("Tap \(name)")
        let entering = page?.app == "com.apple.Preferences" && Policy.isGuarded(control.label)
        try await touch(control)
        if entering { guarded = true }
        return try await shown()
    }

    private func type(_ text: String, into chosen: Control, submit: Bool) async throws -> String {
        let control = try await cleared(chosen) { self.policy.type(text, into: $0, on: $1, submit: submit, guarded: self.guarded) }
        doing("Type “\(Page.short(text, 40))”")
        try await touch(control)
        try await rest()
        // Only text typed in this task is ever replaced. Something the person wrote is added to.
        try await act("type", ["text": text, "submit": submit, "clear": typed.contains(control.value)])
        typed.insert(text)
        return try await shown()
    }

    /// Applies the rules to what is on the screen now, asks if they say so, and makes
    /// sure nothing changed in between. A yes is used up by the one step it was for.
    private func cleared(_ chosen: Control, _ verdict: (Control, Page) -> Verdict) async throws -> Control {
        func find() async throws -> (Control, Page) {
            let now = try await look()
            guard let same = now.same(as: chosen) else { throw Refused("The screen changed. It is now:\n" + now.text) }
            return (same, now)
        }
        let (control, now) = try await find()
        switch verdict(control, now) {
        case .go: return control
        case .no(let why): throw Refused(why)
        case .ask(let approval):
            guard await waiting({ await self.front(); return await self.desk.approve(approval) }) else {
                try Task.checkCancellation()
                throw Halt("OK, I didn’t do that.")
            }
            try await back()
            let (after, page) = try await find()
            guard verdict(after, page) == .ask(approval) else { throw Refused("What was approved has changed, so nothing was done. The screen is now:\n" + page.text) }
            return after
        }
    }

    // MARK: The phone

    private func rest() async throws { try await Task.sleep(for: pause) }

    private func shown() async throws -> String {
        try await rest()
        return try await look().text
    }

    /// Reads the screen, but only of an app the person allowed.
    private func look() async throws -> Page {
        for _ in 0..<4 {
            guard let app else { throw Refused("Open an app first.") }
            try await allowed(app)
            guard let reply = try await send("page_source", ["bundle_id": app, "visible_only": true, "max_elements": 600]) else { continue }
            // Text recognised in the picture has no names to check, so it is never used.
            guard let source = reply["source"] as? String, !source.isEmpty, reply["bundle_id"] as? String ?? app == app else {
                throw Refused("This screen can’t be read right now. Try read_screen again, or tell the person.")
            }
            let page = Page(app: app, source: source)
            if app != "com.apple.Preferences" { guarded = false } else if page.heading == "Settings" { guarded = false } else if Policy.isGuarded(page.heading) { guarded = true }
            self.page = page
            return page
        }
        throw Halt("The screen kept changing, so I stopped.")
    }

    private func touch(_ control: Control) async throws {
        guard let app else { throw Refused("Open an app first.") }
        var at: [String: Any] = ["x": control.middle.x, "y": control.middle.y]
        if !control.label.isEmpty,
           let found = try await send("find_element", ["bundle_id": app, "element_id": control.label, "match": "exact", "element_type": control.kind]),
           let ref = found["ref"] as? String, let x = Self.number(found["center_x"]), let y = Self.number(found["center_y"]) {
            // The helper looks a name up again when it taps, so use that when it means this control.
            if abs(x - control.middle.x) <= 6, abs(y - control.middle.y) <= 6 { at = ["ref": ref] }
        }
        try await act("tap", at)
    }
    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    /// Does something once. If no answer comes back it is not tried again, because it may have worked.
    private func act(_ method: String, _ values: [String: Any]) async throws {
        guard let app else { throw Refused("Open an app first.") }
        try Task.checkCancellation()
        defer { page = nil }
        do {
            guard try await send(method, values.merging(["expect_app": app]) { $1 }) != nil else { throw Refused("The screen changed before that was done. Read it again.") }
        } catch HelperError.unanswered { throw Refused("No answer, so it may or may not have happened. Read the screen before anything else.") }
    }

    /// Nil means the helper refused before doing anything, and what stood in the way is now gone.
    private func send(_ method: String, _ values: [String: Any]) async throws -> [String: Any]? {
        for attempt in 0..<8 {
            try Task.checkCancellation()
            do { return try await hands.call(method, values) } catch HelperError.refused(let why) {
                switch why {
                case .banner where attempt < 7: try await Task.sleep(for: pause * 2)
                case .unknown where attempt < 3: try await rest()
                case .moved(let front?):
                    // A link or button led to another app. It needs its own permission.
                    try await allowed(front)
                    if app != front { guarded = true }
                    app = front
                    page = nil
                    return nil
                case .protected:
                    guard await waiting({ await self.desk.goOn() }) else { throw CancellationError() }
                    try await back()
                    return nil
                case .system: throw Halt("iPhone is showing a message only you should answer. Answer it, then ask me again.")
                case .locked: throw Halt("I stopped because the iPhone locked.")
                case .banner: throw Halt("A notification stayed in the way, so I stopped.")
                default: throw Halt("The helper couldn’t tell what is on the screen, so I stopped.")
                }
            } catch HelperError.unanswered where method == "page_source" && attempt == 0 { continue
            } catch HelperError.failed(let why) { throw Refused("That didn’t work: " + Page.short(why, 200))
            } catch let error as HelperError { throw Self.lost(error) }
        }
        throw Halt("The helper didn’t answer, so I stopped.")
    }

    /// The helper itself is gone or not to be trusted. An unanswered action is not one of these.
    private static func lost(_ error: HelperError) -> Error {
        switch error {
        case .notRunning: Halt("Stopped. Phone control was turned off.")
        case .unpaired: Halt("The helper no longer knows this app. Connect it again in Settings.")
        case .impostor: Halt("Something other than the helper answered, so I stopped.")
        default: error
        }
    }

    private func installed() async throws -> [(bundle: String, name: String)] {
        let reply: [String: Any]
        do { reply = try await hands.call("list_apps", ["element_type": "all"]) } catch let error as HelperError {
            if Self.lost(error) is Halt { throw Self.lost(error) }
            return []
        }
        let apps = reply["apps"] as? [[String: Any]] ?? []
        return apps.compactMap { entry in (entry["bundle_id"] as? String).flatMap { id in (entry["name"] as? String).map { (id, $0) } } }
    }

    private func allowed(_ bundle: String) async throws {
        guard !Apps.isOurs(bundle), bundle != "com.apple.springboard" else { throw Refused("That can’t be controlled.") }
        guard !desk.isAllowed(bundle) else { return }
        guard await waiting({ await self.front(); return await self.desk.mayUse(bundle) }) else {
            try Task.checkCancellation()
            throw Halt("I stopped because \(Apps.name(bundle)) isn’t allowed.")
        }
        if app != nil { try await open(bundle) }
    }

    /// Time spent waiting for the person does not count against the task.
    private func waiting<T>(_ work: () async -> T) async -> T {
        active += .now - since
        let result = await work()
        since = .now
        return result
    }

    private func open(_ bundle: String) async throws {
        try Task.checkCancellation()
        page = nil
        do {
            // An app that has to start first can take a few seconds to be in front. Opening it again changes nothing.
            var front: String?
            for _ in 0..<4 where front != bundle {
                try Task.checkCancellation()
                if front != nil { try await Task.sleep(for: pause * 2) }
                front = try await hands.call("activate_app", ["bundle_id": bundle])["foreground_app"] as? String ?? ""
            }
            guard front == bundle else { throw Refused("\(Apps.name(bundle)) didn’t open.") }
        } catch HelperError.failed { throw Refused("\(Apps.name(bundle)) isn’t installed or didn’t open.")
        } catch HelperError.unanswered { throw Refused("\(Apps.name(bundle)) didn’t open in time.")
        } catch HelperError.refused { throw Halt("iPhone didn’t let me open \(Apps.name(bundle)).")
        } catch let error as HelperError { throw Self.lost(error) }
        if app != bundle { guarded = true }
        app = bundle
        try await rest()
    }
    /// Brings Skydive Remote to the front. It never does anything else there.
    func front() async { _ = try? await hands.call("activate_app", ["bundle_id": me]) }
    private func back() async throws {
        try Task.checkCancellation()
        if let app { try await open(app) }
    }
}
