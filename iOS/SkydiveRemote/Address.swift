import Foundation

/// The only places this app will ever connect to.
struct Address: Equatable {
    let url: URL
    /// The one-time code, when it came from the QR code on the Mac.
    var code: String?
    /// The name that goes into each signature.
    var host: String { url.host() ?? "" }

    /// Accepts the private address shown by Remote on the Mac, and nothing else.
    /// The QR code is `https://mac.tailnet.ts.net:8443/#1.CODE`, where 1 is the version.
    static func parse(_ text: String) -> Address? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard text.utf8.count <= 300, let parts = URLComponents(string: text), let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        var code: String?
        if let fragment = parts.fragment {
            guard fragment.hasPrefix("1.") else { return nil }
            let value = fragment.dropFirst(2)
            guard (4...12).contains(value.count), value.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
            code = String(value)
        }
        #if DEBUG && targetEnvironment(simulator)
        // Remote's --demo mode, for development only. Never compiled for an iPhone.
        if parts.scheme == "http", host == "127.0.0.1", let port = parts.port {
            return Address(url: URL(string: "http://127.0.0.1:\(port)")!, code: code)
        }
        #endif
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        guard parts.scheme?.lowercased() == "https", parts.port == nil || parts.port == 8443,
              labels.count == 4, labels[2] == "ts", labels[3] == "net",
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(allowed.contains) }),
              let url = URL(string: "https://\(host):8443") else { return nil }
        return Address(url: url, code: code)
    }
}
