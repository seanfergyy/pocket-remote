import AppKit
import ApplicationServices

/// Touch and keyboard events from the paired phone. Off until enabled on the Mac.
struct DirectInput: Decodable {
    let type: String
    var x: Double?
    var y: Double?
    var toX: Double?
    var toY: Double?
    var dx: Double?
    var dy: Double?
    var count: Int?
    var right: Bool?
    var text: String?
    var key: String?
    var command: Bool?

    static let keys: [String: CGKeyCode] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "a": 0, "c": 8, "v": 9, "x": 7, "z": 6, "w": 13, "t": 17, "f": 3, "r": 15, "s": 1
    ]

    private static func unit(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value.isFinite && (0...1).contains(value)
    }
    private static func distance(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value.isFinite && abs(value) <= 2000
    }

    var valid: Bool {
        let point = Self.unit(x) && Self.unit(y)
        switch type {
        case "click": return point && (1...3).contains(count ?? 1)
        case "drag": return point && Self.unit(toX) && Self.unit(toY)
        case "scroll": return point && Self.distance(dx) && Self.distance(dy)
        case "text":
            guard let text, !text.isEmpty, text.utf16.count <= 1000 else { return false }
            return Line.plain(text)
        case "key":
            guard let key, Self.keys[key] != nil else { return false }
            // Letters are only accepted as Command shortcuts. Typing uses "text".
            return key.count > 1 || command == true
        default: return false
        }
    }

    /// The preview always shows the whole main display, so 0...1 maps onto its bounds.
    private static func place(_ x: Double, _ y: Double) -> CGPoint {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        return CGPoint(x: bounds.minX + min(x * bounds.width, bounds.width - 1),
                       y: bounds.minY + min(y * bounds.height, bounds.height - 1))
    }

    private static func mouse(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton, _ count: Int = 1) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        event?.flags = []
        event?.post(tap: .cghidEventTap)
    }

    /// `allowed` is checked again after each pause so Pause and Stop take effect mid-gesture.
    @MainActor
    func perform(allowed: () -> Bool) async -> Bool {
        switch type {
        case "click":
            let point = Self.place(x!, y!)
            let isRight = right == true
            let button: CGMouseButton = isRight ? .right : .left
            Self.mouse(.mouseMoved, point, button)
            try? await Task.sleep(for: .milliseconds(15))
            guard allowed() else { return false }
            Self.mouse(isRight ? .rightMouseDown : .leftMouseDown, point, button, count ?? 1)
            Self.mouse(isRight ? .rightMouseUp : .leftMouseUp, point, button, count ?? 1)
        case "drag":
            let start = Self.place(x!, y!), end = Self.place(toX!, toY!)
            Self.mouse(.mouseMoved, start, .left)
            Self.mouse(.leftMouseDown, start, .left)
            var last = start
            // Never return with the button held down.
            defer { Self.mouse(.leftMouseUp, last, .left) }
            for step in 1...12 {
                try? await Task.sleep(for: .milliseconds(16))
                guard allowed() else { return false }
                let part = CGFloat(step) / 12
                last = CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
                Self.mouse(.leftMouseDragged, last, .left)
            }
        case "scroll":
            Self.mouse(.mouseMoved, Self.place(x!, y!), .left)
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                wheel1: Int32(dy!), wheel2: Int32(dx!), wheel3: 0)
            event?.flags = []
            event?.post(tap: .cghidEventTap)
        case "text":
            var chunk = ""
            for character in text! {
                if !chunk.isEmpty, chunk.utf16.count + character.utf16.count > 16 {
                    Self.press(0, text: chunk)
                    chunk = ""
                    try? await Task.sleep(for: .milliseconds(8))
                    guard allowed() else { return false }
                }
                chunk.append(character)
            }
            Self.press(0, text: chunk)
        case "key":
            Self.press(Self.keys[key!]!, flags: command == true ? .maskCommand : [])
        default: return false
        }
        return true
    }

    private static func press(_ code: CGKeyCode, text: String? = nil, flags: CGEventFlags = []) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            if let text {
                let units = Array(text.utf16)
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            event.post(tap: .cghidEventTap)
        }
    }
}
