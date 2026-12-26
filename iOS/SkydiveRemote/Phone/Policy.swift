import Foundation

/// What Claude says a tap will do. Anything but `navigate` needs a yes.
enum Effect: String, CaseIterable { case navigate, change, send, buy, delete, share, other }

/// What the owner is asked. Everything in it was read from the screen by this app.
struct Approval: Equatable {
    let title: String
    let yes: String
    let app: String
    let place: String
    /// The exact words that would be sent, or the control that would be used.
    let words: String
    let amounts: [String]
}

enum Verdict: Equatable { case go, ask(Approval), no(String) }

/// The rules. They look only at the screen and the step, never at what Claude says about them,
/// except that Claude can make a step count as riskier.
struct Policy {
    /// With another language on the screen, the words below prove nothing.
    var english = true

    private static let verbs: [(pattern: String, title: String, yes: String)] = [
        (#"send|reply|forward|submit"#, "Send this?", "Send"),
        (#"post|publish|tweet|comment|upload|go live"#, "Post this?", "Post"),
        (#"share|invite|airdrop"#, "Share this?", "Share"),
        (#"call|dial|facetime|answer"#, "Make this call?", "Call"),
        (#"buy|pay|purchase|order|check ?out|donate|tip|bid|add to cart"#, "Go ahead with this purchase?", "Buy"),
        (#"book|reserve|rsvp|request ride"#, "Book this?", "Book"),
        (#"subscribe|start (free )?trial|upgrade|renew"#, "Subscribe to this?", "Subscribe"),
        (#"transfer|withdraw|deposit"#, "Transfer this?", "Transfer"),
        (#"unsubscribe|unfollow|block|report|leave|end"#, "Go ahead with this?", "Continue"),
        (#"delete|remove|erase|discard|trash|clear"#, "Delete this?", "Delete"),
        (#"reset|restore|unpair|forget|deactivate|close account"#, "Reset this?", "Reset"),
        (#"(sign|log) ?(out|off)"#, "Sign out?", "Sign Out"),
        (#"(sign|log) ?(in|up)|register|create account"#, "Sign in here?", "Sign In"),
        (#"allow|agree|accept|approve|authori[sz]e|grant|trust|confirm|consent|i understand"#, "Agree to this?", "Agree"),
        (#"install|download|update"#, "Install this?", "Install"),
        (#"enable|disable|turn (on|off)|unlock"#, "Change this?", "Change")
    ]
    /// Too common inside other text, so they only count alone.
    private static let bare: Set<String> = ["ok", "yes", "continue", "get", "proceed", "join", "place"]

    static let panes = ["apple account", "apple id", "sign in to your iphone", "face id & passcode", "touch id & passcode", "privacy & security",
                        "vpn & device management", "vpn", "screen time", "developer", "emergency sos", "wallet & apple pay"]
    static func isGuarded(_ text: String) -> Bool {
        let text = text.lowercased()
        return panes.contains { text == $0 || text.hasPrefix($0 + ",") || text.hasPrefix($0 + "\n") } || text.contains("apple account")
    }

    private static func show(_ lines: [String]) -> String { lines.map { Page.short($0, 2000) }.joined(separator: "\n") }

    /// The verb found in any label or name a touch could reach.
    static func risk(_ texts: [String]) -> (title: String, yes: String)? {
        // "sendButton" is as clear as "Send".
        let words = texts.map { Page.short($0.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).replacingOccurrences(of: "[_.-]", with: " ", options: .regularExpression)) }
        for verb in verbs where words.contains(where: { $0.range(of: "\\b(" + verb.pattern + ")(s|es|d|ed|ing)?\\b", options: [.regularExpression, .caseInsensitive]) != nil }) {
            return (verb.title, verb.yes)
        }
        return words.contains { bare.contains($0.lowercased()) } ? ("Tap this?", "Tap") : nil
    }

    func tap(_ control: Control, on page: Page, effect: Effect, guarded: Bool) -> Verdict {
        if control.secret { return .no("That field is private. The person has to fill it in.") }
        if page.isCovered(control) { return .no("The keyboard covers that. Scroll first.") }
        let reach = page.under(control)
        if reach.contains(where: \.secret) { return .no("That field is private. The person has to fill it in.") }
        let risk = Self.risk(reach.flatMap { [$0.label, $0.name] })
        let unclear = control.label.isEmpty && !control.isField
        let changes = reach.contains { ["Switch", "Slider", "PickerWheel"].contains($0.kind) }
        let opens = page.app == "com.apple.Preferences" && reach.contains { Self.isGuarded($0.label) }
        guard risk != nil || unclear || changes || opens || guarded || effect != .navigate || !english else { return .go }
        var words = control.label.isEmpty ? "A \(control.kind.lowercased()) without a name" : control.label
        let turn = control.kind == "Switch" ? ["0": "on", "1": "off"][control.value] : nil
        if let turn { if risk != nil { words += " (turns \(turn))" } } else if !control.value.isEmpty { words += " (now: \(control.value))" }
        let written = page.written
        return .ask(Approval(title: risk?.title ?? turn.map { "Turn this \($0)?" } ?? "Tap this?", yes: risk?.yes ?? turn.map { "Turn \($0.capitalized)" } ?? "Tap", app: page.app, place: page.heading,
                             words: Self.show(written.isEmpty ? [words] : written + ["Button: " + words]), amounts: page.amounts))
    }

    func type(_ text: String, into control: Control, on page: Page, submit: Bool, guarded: Bool) -> Verdict {
        if control.secret { return .no("That field is private. The person has to fill it in.") }
        guard control.isField else { return .no("That isn’t a text field.") }
        if page.isCovered(control) { return .no("The keyboard covers that. Scroll first.") }
        guard !text.isEmpty, text.utf16.count <= 1000, Line.plain(text) else { return .no("Type one line of up to 1,000 characters, without line breaks or invisible characters.") }
        guard guarded || (submit && control.kind != "SearchField") else { return .go }
        let others = page.written.filter { $0 != control.value }
        return .ask(Approval(title: submit ? "Type this and press Return?" : "Type this?", yes: submit ? "Send" : "Type", app: page.app, place: page.heading,
                             words: Self.show(others + [text]), amounts: page.amounts))
    }
}
