import Foundation
import Security

/// Runs the signed Tailscale app with fixed arguments. Nothing from the phone
/// ever reaches a command line.
struct Tailscale: Sendable {
    enum State: Equatable, Sendable {
        case checking, missing, unverified, signedOut, tagged
        case ready(Gate.Owner)
        case serving(Gate.Owner)
        case consent(URL)
        case portTaken, publicFunnel
        case failed(String)

        var owner: Gate.Owner? {
            switch self {
            case .ready(let owner), .serving(let owner): return owner
            default: return nil
            }
        }
    }
    struct Failure: Error { let message: String }

    static let port = 8443
    static let target = "http://127.0.0.1:8787"
    static let app = URL(fileURLWithPath: "/Applications/Tailscale.app")
    static func address(_ owner: Gate.Owner) -> String { "https://\(owner.host):\(port)" }

    // A child process can inherit this app's privacy permissions, so only run
    // a copy signed by Tailscale. This rules out look-alikes on the PATH.
    private static let requirement = """
        anchor apple generic and ((certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
        certificate leaf[subject.OU] = "W5364U7YZB") or \
        (certificate leaf[field.1.2.840.113635.100.6.1.9] exists and identifier "io.tailscale.ipn.macos"))
        """

    private static func verified() -> Bool {
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        return SecStaticCodeCheckValidity(code, [], rule) == errSecSuccess
    }

    private static func run(_ arguments: [String], timeout: TimeInterval = 10, errors: Bool = false) throws -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = app.appendingPathComponent("Contents/MacOS/Tailscale")
        process.arguments = arguments
        process.environment = ["TAILSCALE_BE_CLI": "1", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = errors ? pipe : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // `serve` waits for consent when HTTPS is off. Stop it and read the link it printed.
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        stop.cancel()
        return (process.terminationStatus, output)
    }

    /// Read-only check of the current setup.
    static func inspect() async -> State {
        await Task.detached { () -> State in
            guard FileManager.default.fileExists(atPath: app.path) else { return .missing }
            guard verified() else { return .unverified }
            do {
                let state = owner(try json(run(["status", "--json"]).output))
                guard case .ready(let owner) = state else { return state }
                return serving(try json(run(["serve", "status", "--json"]).output), owner)
            } catch { return .failed((error as? Failure)?.message ?? "Tailscale did not answer.") }
        }.value
    }

    static func connect() async -> State {
        let before = await inspect()
        guard case .ready = before else { return before }
        return await Task.detached { () -> State in
            guard let result = try? run(["serve", "--bg", "--https=\(port)", target], timeout: 20, errors: true) else {
                return .failed("Tailscale could not start the private address.")
            }
            let text = String(decoding: result.output, as: UTF8.self)
            let after = await inspect()
            guard case .ready = after else { return after }
            // Still not serving, so say why instead of going back to the start.
            if let link = consent(text) { return .consent(link) }
            let reason = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(reason.isEmpty ? "Tailscale did not create the address and gave no reason." : String(reason.prefix(240)))
        }.value
    }

    static func disconnect() async {
        await Task.detached {
            guard verified() else { return }
            _ = try? run(["serve", "--https=\(port)", "off"])
        }.value
    }

    /// What to show after a background check. A result of Connect that needs the
    /// owner's attention stays until something has really changed.
    static func merge(_ shown: State, _ next: State, owned: Bool) -> State {
        if case .failed = next, owned { return shown }
        if case .ready = next {
            switch shown {
            case .consent, .failed: return shown
            default: break
            }
        }
        return next
    }

    // MARK: Parsing, kept separate so it can be tested without Tailscale

    static func json(_ data: Data) throws -> [String: Any] {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let object = try? JSONSerialization.jsonObject(with: data[start...]) as? [String: Any] else {
            throw Failure(message: "Tailscale did not answer.")
        }
        return object
    }

    static func owner(_ status: [String: Any]) -> State {
        guard status["BackendState"] as? String == "Running", let me = status["Self"] as? [String: Any],
              let host = me["DNSName"] as? String, host.count > 1 else { return .signedOut }
        if let tags = me["Tags"] as? [String], !tags.isEmpty { return .tagged }
        guard let id = me["UserID"] as? NSNumber,
              let users = status["User"] as? [String: Any],
              let user = users[id.stringValue] as? [String: Any],
              let login = user["LoginName"] as? String, !login.isEmpty else { return .signedOut }
        return .ready(Gate.Owner(host: host.hasSuffix(".") ? String(host.dropLast()) : host, login: login))
    }

    static func serving(_ config: [String: Any], _ owner: Gate.Owner) -> State {
        let key = "\(owner.host):\(port)"
        if (config["AllowFunnel"] as? [String: Any])?[key] as? Bool == true { return .publicFunnel }
        guard let site = (config["Web"] as? [String: Any])?[key] as? [String: Any] else {
            let taken = (config["TCP"] as? [String: Any])?["\(port)"] != nil
            return taken ? .portTaken : .ready(owner)
        }
        guard let handlers = site["Handlers"] as? [String: Any], handlers.count == 1,
              (handlers["/"] as? [String: Any])?["Proxy"] as? String == target else { return .portTaken }
        return .serving(owner)
    }

    /// Only ever open Tailscale's own sign-in site.
    static func consent(_ text: String) -> URL? {
        text.split(whereSeparator: \.isWhitespace).lazy.compactMap { URL(string: String($0)) }
            .first { $0.scheme == "https" && $0.host == "login.tailscale.com" }
    }
}
