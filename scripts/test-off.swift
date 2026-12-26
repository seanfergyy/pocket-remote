import Foundation
import Network

/// iPhone control is off in this version: with something listening on the helper's usual port, nothing here contacts it.
@main struct Off {
    static func main() async throws {
        let count = Count(), listener = try NWListener(using: .tcp, on: 8200)
        listener.newConnectionHandler = { count.add(); $0.cancel() }
        listener.start(queue: .global())
        try await Task.sleep(for: .milliseconds(500))
        // First show that this listener notices a visit at all.
        _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8200/")!)
        try await Task.sleep(for: .milliseconds(300))
        let before = count.value
        precondition(before > 0, "the listener works")

        precondition(!Helper.available && Helper.link == nil, "no helper, no link")
        let running = await Helper.isRunning()
        precondition(!running, "nothing is running")
        do { _ = try await Helper.pair { _ in preconditionFailure("no code is shown") }; preconditionFailure("paired") } catch HelperError.notRunning {}
        for method in ["tap", "page_source", "activate_app", "is_locked"] {
            do { _ = try await Helper(key: Data(count: 32)).call(method, [:]); preconditionFailure(method) } catch HelperError.notRunning {}
        }
        try await Task.sleep(for: .milliseconds(300))
        precondition(count.value == before, "nobody was contacted")
        print("iPhone control is off: no link, no pairing, no calls.")
    }
}
final class Count: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
