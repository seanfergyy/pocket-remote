import Foundation

enum Model: String, CaseIterable, Codable {
    case haiku = "claude-haiku-5-5", sonnet = "claude-sonnet-5-6", opus = "claude-opus-5-6"

    var name: String { switch self { case .haiku: "Fast"; case .sonnet: "Balanced"; case .opus: "Most capable" } }
    var effort: String { self == .haiku ? "low" : "medium" }
    /// Only these can hand a declined request to another model.
    var canFallBack: Bool { self != .haiku }
}

/// Money in millionths of a dollar, so nothing is lost to rounding.
enum Cost {
    static let reply = 4096
    /// Per million tokens: input, output, cache reads. Writing to the cache costs a quarter more than input.
    private static func rate(_ model: String, prompt: Int) -> (input: Double, output: Double, read: Double) {
        switch model {
        case Model.haiku.rawValue: prompt > 100_000 ? (0.5, 2.5, 0.05) : (0.1, 0.5, 0.01)
        case Model.sonnet.rawValue, "claude-sonnet-5-5": (2, 10, 0.1)
        case "claude-sonnet-5": (2, 10, 0.2)
        case Model.opus.rawValue, "claude-opus-5-5": (4, 20, 0.2)
        case let name where name.hasPrefix("claude-opus-"): (5, 25, 0.5)
        default: (10, 50, 1)
        }
    }
    static func prompt(_ usage: [String: Any]) -> Int {
        ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + max(0, usage[$1] as? Int ?? 0) }
    }
    private static func one(_ usage: [String: Any], _ model: String) -> Int {
        let rate = rate(model, prompt: prompt(usage))
        func count(_ key: String) -> Double { Double(max(0, usage[key] as? Int ?? 0)) }
        return Int((count("input_tokens") * rate.input + count("cache_creation_input_tokens") * rate.input * 1.25
            + count("cache_read_input_tokens") * rate.read + count("output_tokens") * rate.output).rounded(.up))
    }
    /// Each attempt is billed at the price of the model that made it.
    static func of(_ usage: [String: Any], model: String) -> Int {
        guard let attempts = usage["iterations"] as? [[String: Any]], !attempts.isEmpty else { return one(usage, model) }
        return max(attempts.reduce(0) { $0 + one($1, $1["model"] as? String ?? model) }, one(usage, model))
    }
    /// The most one more request could cost, before sending it.
    static func most(_ model: Model, prompt: Int) -> Int {
        one(["cache_creation_input_tokens": prompt, "output_tokens": reply], model.rawValue)
    }
}

/// What this month has cost, and where it stops.
struct Budget: Codable, Equatable {
    var limit = 5_000_000
    private(set) var month = ""
    private(set) var spent = 0

    static func month(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)"
    }
    func used(_ date: Date = .now) -> Int { month == Self.month(date) ? spent : 0 }
    func allows(_ more: Int, _ date: Date = .now) -> Bool { used(date) + more <= limit }
    mutating func add(_ cost: Int, _ date: Date = .now) {
        spent = used(date) + max(0, cost)
        month = Self.month(date)
    }
}

/// Where one task stops, whatever Claude wants.
struct Limits {
    static let steps = 40, time: Duration = .seconds(600), cost = 500_000, repeats = 3

    private(set) var steps = 0
    private(set) var cost = 0
    private var last = "", times = 0

    mutating func step() -> String? {
        steps += 1
        return steps > Self.steps ? "I stopped after \(Self.steps) steps." : nil
    }
    func allows(_ more: Int) -> Bool { cost + more <= Self.cost }
    mutating func add(_ more: Int) { cost += max(0, more) }
    /// The same step with the same result, over and over, is going nowhere.
    mutating func repeated(_ action: String, _ result: String) -> Bool {
        let now = action + "\u{0}" + result
        times = now == last ? times + 1 : 1
        last = now
        return times >= Self.repeats
    }
}
