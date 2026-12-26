import SwiftUI

struct PhonePane: View {
    @Bindable var phone: Phone
    let ask: (String) -> Void
    let settings: () -> Void

    private static let ideas = ["Turn on Dark Mode", "What’s on my calendar tomorrow?", "Set a 10 minute timer"]

    var body: some View {
        if let request = phone.request { talk(request) } else if phone.need == .unavailable { off } else if let need = phone.need { setup(need) } else { empty }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("What should your iPhone do?").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Self.ideas, id: \.self) { idea in
                    if idea != Self.ideas.first { Divider() }
                    Button { ask(idea) } label: {
                        Text(idea).foregroundStyle(.primary).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .modifier(Low())
    }

    private func talk(_ request: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Bubble(text: request)
                ForEach(Array(phone.steps.enumerated()), id: \.offset) { index, step in
                    let current = phone.working && index == phone.steps.count - 1
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        if current { Pulse() } else {
                            Image(systemName: step.missed ? "minus" : "checkmark").font(.footnote.weight(.semibold)).frame(width: 16).accessibilityLabel(step.missed ? "Not done" : "Done")
                        }
                        Text(step.text)
                    }
                    .foregroundStyle(current ? .primary : .secondary).accessibilityElement(children: .combine)
                }
                if phone.paused { Text("Paused because you came back. Continue, or stop here.").foregroundStyle(.secondary) }
                if let answer = phone.answer {
                    Text(answer).font(.title3).foregroundStyle(phone.stopped ? .secondary : .primary).textSelection(.enabled).padding(.top, 4)
                        .accessibilityIdentifier("answer")
                }
                ForEach(phone.working ? [] : phone.wanted.sorted(), id: \.self) { app in
                    Button("Turn on \(Apps.name(app)) in Settings", action: settings).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .defaultScrollAnchor(.bottom, for: .sizeChanges).scrollBounceBehavior(.basedOnSize)
    }

    private var off: some View {
        Text("iPhone control isn’t available in this version yet.").foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityIdentifier("off")
    }

    /// One thing to do next, never a list.
    private func setup(_ need: Phone.Need) -> some View {
        let (title, text, button): (String, String, String) = switch need {
        case .unavailable: ("", "", "")
        case .on: ("Control this iPhone", "Ask for something and watch it happen. You approve anything that sends, buys, changes or deletes.", "Turn On")
        case .key: ("Add your Claude key", "Claude reads the screen and chooses each step. Your key stays on this iPhone.", "Open Settings")
        case .helper: ("Start the helper", "It does the tapping, and only listens to this iPhone. " + Phone.restarted, "Start Helper")
        case .pairing: ("Connect to the helper", phone.fingerprint.map { "Allow the notification only if it shows this code:\n\($0)" } ?? "A notification will ask you to allow Skydive Remote.", "Connect")
        }
        return VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(.secondary).accessibilityIdentifier("next")
            if let problem = phone.problem { Text(problem).font(.callout) }
            Button {
                switch need {
                case .unavailable: break
                case .on: Task { await phone.turn(on: true) }
                case .key: settings()
                case .helper: Task { await phone.startHelper() }
                case .pairing: Task { await phone.connect() }
                }
            } label: {
                Group { if phone.fingerprint != nil { ProgressView().tint(Color(.systemBackground)) } else { Text(button).font(.body.weight(.semibold)) } }
                    .foregroundStyle(Color(.systemBackground)).frame(maxWidth: .infinity, minHeight: 52).background(Color.primary, in: .capsule)
            }
            .disabled(phone.fingerprint != nil).accessibilityIdentifier("setup")
        }
        .modifier(Low())
    }
}

private struct Pulse: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var big = false
    var body: some View {
        Circle().fill(.tint).frame(width: 9, height: 9).scaleEffect(big ? 1.25 : 0.85).opacity(big ? 1 : 0.6).frame(width: 16)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { big = true } } }
            .accessibilityLabel("Now")
    }
}

/// Sits just above the composer, and scrolls when large text needs more room.
private struct Low: ViewModifier {
    func body(content: Content) -> some View {
        ScrollView { content.padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading) }
            .defaultScrollAnchor(.bottom, for: .alignment).scrollBounceBehavior(.basedOnSize)
    }
}

/// Everything the phone needs a person for. Swiping it away always means no.
struct QuestionSheet: View {
    let question: Phone.Question
    let phone: Phone
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch question {
                case .approval(let approval):
                    title(approval.title)
                    Text([Apps.name(approval.app), Page.short(approval.place, 80)].filter { !$0.isEmpty }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }.joined(separator: " · ")).foregroundStyle(.secondary).accessibilityIdentifier("place")
                    box(approval.words)
                    if !approval.amounts.isEmpty { Text(approval.amounts.map { Page.short($0, 60) }.joined(separator: "\n")).font(.headline) }
                    pair("Don’t " + approval.yes, approval.yes, "yes")
                case .app(let app):
                    title("Use \(Apps.name(app))?")
                    Text("What’s on its screen is sent to Claude to do what you asked.").foregroundStyle(.secondary)
                    pair("Don’t Allow", "Allow Once", "once")
                    Button("Always Allow") { phone.settle("always") }.font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                case .words(let words):
                    title(words)
                    TextField("Your answer", text: $text).focused($focused).submitLabel(.send).onSubmit(answer)
                        .padding(.horizontal, 16).frame(minHeight: 52).background(Color(.secondarySystemBackground), in: .capsule).accessibilityIdentifier("reply")
                    HStack(spacing: 10) {
                        capsule("Stop", dark: false) { phone.settle(nil) }
                        capsule("Answer", dark: true, answer)
                    }
                    .onAppear { focused = true }
                }
            }
            .padding(24).padding(.top, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationBackground(Color(.systemBackground)).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func answer() {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { phone.settle(text) }
    }
    private func title(_ text: String) -> some View { Text(text).font(.system(.title, weight: .bold)).accessibilityAddTraits(.isHeader) }
    private func box(_ text: String) -> some View {
        Text(text).frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16)).accessibilityIdentifier("words")
    }
    private func pair(_ no: String, _ yes: String, _ answer: String) -> some View {
        HStack(spacing: 10) {
            capsule(no, dark: false) { phone.settle(nil) }
            capsule(yes, dark: true) { phone.settle(answer) }
        }
    }
    private func capsule(_ title: String, dark: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(dark ? Color(.systemBackground) : .primary)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 52).background(dark ? Color.primary : Color(.secondarySystemBackground), in: .capsule)
        }
    }
}
