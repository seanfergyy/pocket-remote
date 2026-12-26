import Foundation

/// One thing on the screen, as the helper reported it.
struct Control: Equatable {
    let id: Int
    let kind: String
    /// Exactly what the app calls it. Written by the app or by other people, so never trusted.
    let label: String
    let value: String
    /// The app's own name for it, never shown but checked for risky words.
    let name: String
    let x: Int, y: Int, width: Int, height: Int
    /// Its value must never be read or typed: a password or a one-time code.
    let secret: Bool

    static let fields: Set<String> = ["TextField", "SearchField", "TextView", "SecureTextField"]
    var isField: Bool { Self.fields.contains(kind) }
    /// Where a touch goes. A switch fills its whole row but only answers at its right end.
    var middle: (x: Double, y: Double) { (kind == "Switch" && width > 120 ? Double(x + width) - 40 : Double(x) + Double(width) / 2, Double(y) + Double(height) / 2) }
    func contains(_ point: (x: Double, y: Double)) -> Bool {
        point.x >= Double(x) && point.x < Double(x + width) && point.y >= Double(y) && point.y < Double(y + height)
    }
    /// The same control in the same place, even if other things on the screen moved.
    func matches(_ other: Control) -> Bool {
        kind == other.kind && label == other.label && value == other.value && name == other.name
            && abs(x - other.x) <= 3 && abs(y - other.y) <= 3 && abs(width - other.width) <= 3 && abs(height - other.height) <= 3
    }
}

/// What is on the screen of one app right now.
struct Page: Equatable {
    let app: String
    let heading: String
    let controls: [Control]
    /// What Claude gets to see.
    let text: String
    /// Everything that reacts to a touch, listed or not.
    fileprivate let touchable: [Control]
    private let keyboard: Control?

    static let limit = 6000
    private static let listed: Set<String> = ["Button", "Cell", "Link", "Switch", "Slider", "SegmentedControl", "PickerWheel", "Icon", "Image",
                                              "StaticText", "TextField", "SearchField", "TextView", "SecureTextField", "Alert", "Sheet", "Other"]
    private static let plain: Set<String> = ["StaticText", "Image", "Other", "Alert", "Sheet"]

    private struct Row { let depth: Int; let parent: Int?; let control: Control }

    init(app: String, source: String) {
        var rows: [Row] = [], open: [Int] = [], skip: Int?, keyboard: Control?, heading = ""
        for line in source.split(separator: "\n") {
            let depth = line.prefix { $0 == " " }.count
            if let limit = skip { if depth > limit { continue } else { skip = nil } }
            guard let control = Self.parse(line.dropFirst(depth), id: rows.count) else { continue }
            if control.kind == "Keyboard" { keyboard = control; skip = depth; continue }
            while let last = open.last, rows[last].depth >= depth { open.removeLast() }
            if heading.isEmpty, control.kind == "NavigationBar" || open.contains(where: { rows[$0].control.kind == "NavigationBar" }),
               ["NavigationBar", "StaticText"].contains(control.kind) {
                heading = control.label.isEmpty ? control.name : control.label
            }
            rows.append(Row(depth: depth, parent: open.last, control: control))
            open.append(rows.count - 1)
        }
        func above(_ index: Int) -> [Int] { Array(sequence(first: rows[index].parent, next: { $0.flatMap { rows[$0].parent } }).prefix { $0 != nil }.compactMap { $0 }) }
        var parents = Set<Int>()
        for index in rows.indices where !rows[index].control.label.isEmpty { parents.formUnion(above(index)) }

        var shown: [Control] = [], text = "", full = false
        for (index, row) in rows.enumerated() {
            let item = row.control
            guard Self.listed.contains(item.kind), item.width > 0, item.height > 0 else { continue }
            if item.label.isEmpty && item.value.isEmpty && (Self.plain.contains(item.kind) || parents.contains(index)) { continue }
            if item.kind == "Other", parents.contains(index) { continue }
            if Self.plain.contains(item.kind), above(index).contains(where: { rows[$0].control.label == item.label && Self.listed.contains(rows[$0].control.kind) }) { continue }
            let control = Control(id: shown.count + 1, kind: item.kind, label: item.label, value: item.value, name: item.name,
                                  x: item.x, y: item.y, width: item.width, height: item.height, secret: item.secret)
            var line = "[\(control.id)] \(control.kind)"
            line += control.label.isEmpty ? " (no label)" : " “\(Self.short(control.label))”"
            if control.secret { line += " (private)" } else if !control.value.isEmpty, control.value != control.label { line += " = “\(Self.short(control.value))”" }
            guard text.count + line.count < Self.limit - 80 else { full = true; break }
            text += line + "\n"
            shown.append(control)
        }
        if full { text += "(More is on the screen than fits here.)\n" }
        if keyboard != nil { text += "(The keyboard is open.)\n" }
        self.app = app
        self.heading = heading
        self.controls = shown
        self.text = text
        self.keyboard = keyboard
        touchable = rows.map(\.control).filter { !["StaticText", "Image", "Other", "Window", "Application", "Group", "ScrollView", "Table", "CollectionView", "NavigationBar", "TabBar", "Toolbar", "WebView", "Any"].contains($0.kind) }
    }

    subscript(id: Int) -> Control? { controls.first { $0.id == id } }

    /// The one control that is still what `other` was. Nil if it changed, moved or has a double in the same place.
    func same(as other: Control) -> Control? {
        let found = controls.filter { $0.matches(other) }
        return found.count == 1 ? found[0] : nil
    }
    /// Everything a touch in the middle of `control` could reach.
    func under(_ control: Control) -> [Control] { [control] + touchable.filter { $0.contains(control.middle) } }
    func isCovered(_ control: Control) -> Bool { keyboard?.contains(control.middle) ?? false }

    /// What has been filled in, in the order it appears.
    var written: [String] { controls.filter { $0.isField && !$0.secret && !$0.value.isEmpty }.map(\.value) }
    /// Prices and amounts on the screen.
    var amounts: [String] {
        controls.map { $0.label.isEmpty ? $0.value : $0.label }
            .filter { $0.count < 60 && $0.range(of: #"[$€£¥]\s?\d|\d\s?[$€£¥]"#, options: .regularExpression) != nil }
    }

    // MARK: Reading a line

    /// `Button, label: 'Send', value: '…', id: '…', {{x, y}, {w, h}}`, with ' \ and line breaks escaped.
    /// A line that is anything else is left out.
    static func parse(_ line: Substring, id: Int = 0) -> Control? {
        let kind = String(line.prefix { $0.isLetter || $0.isNumber })
        var rest = line.dropFirst(kind.count), parts: [String: String] = [:]
        guard !kind.isEmpty else { return nil }
        while rest.hasPrefix(", ") {
            rest = rest.dropFirst(2)
            if rest.hasPrefix("{{") { break }
            guard let key = ["label", "value", "id"].first(where: { rest.hasPrefix($0 + ": '") }), parts[key] == nil else { return nil }
            rest = rest.dropFirst(key.count + 3)
            var text = "", closed = false
            while let character = rest.popFirst() {
                if character == "'" { closed = true; break }
                guard character == "\\" else { text.append(character); continue }
                guard let next = rest.popFirst() else { return nil }
                text.append(next == "n" ? "\n" : next)
            }
            guard closed else { return nil }
            parts[key] = text
        }
        let numbers = rest.split { !"-0123456789".contains($0) }.compactMap { Int($0) }
        guard rest.hasPrefix("{{"), rest.hasSuffix("}}"), numbers.count == 4 else { return nil }
        let label = parts["label"] ?? "", name = parts["id"] ?? ""
        let secret = kind == "SecureTextField" || (Control.fields.contains(kind) && Self.asksForCode(label + " " + name + " " + (parts["value"] ?? "")))
        return Control(id: id, kind: kind, label: label, value: secret ? "" : parts["value"] ?? "", name: name,
                       x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3], secret: secret)
    }

    private static func asksForCode(_ text: String) -> Bool {
        text.range(of: #"\b(pass(word|code|phrase)|pin|otp|cvv|cvc|(security|verification|one.?time|login|sms|auth\w*|\d.?digit) code|code)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// One line, no invisible tricks, not too long.
    static func short(_ text: String, _ limit: Int = 300) -> String {
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.map {
            switch $0.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: " "
            case .format where $0 != "\u{200D}": " "
            default: $0
            }
        })).split(separator: " ").joined(separator: " ")
        return clean.count > limit ? clean.prefix(limit) + "…" : clean
    }
}
