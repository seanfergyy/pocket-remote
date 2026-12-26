import Foundation

/// The exact bytes an iPhone signs. The Mac app and the iPhone app both compile
/// this file, so the two sides cannot drift apart.
enum Proof {
    /// Shows that whoever has the pairing code also holds the private key.
    static func pairing(host: String, key: Data, code: String) -> Data {
        Data(["skydive-remote-pair-v1", host, key.base64EncodedString(), code].joined(separator: "\n").utf8)
    }
    static func session(host: String, device: UUID, nonce: String) -> Data {
        Data(["skydive-remote-v1", host, device.uuidString, nonce].joined(separator: "\n").utf8)
    }
    static func clean(code: String) -> String {
        code.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

/// Text that may be typed: one line, with nothing that acts as a key or hides
/// its real order. Joined emoji and Persian text need format characters, so
/// only control characters, line breaks and direction overrides are refused.
enum Line {
    static func plain(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .surrogate: return false
            default: return !(0x202A...0x202E).contains(scalar.value) && !(0x2066...0x2069).contains(scalar.value)
            }
        }
    }
}
