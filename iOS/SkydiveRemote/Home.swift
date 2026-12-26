import SwiftUI

enum Side: String { case mac, phone }

/// One screen for both: a switch on top, what is happening in the middle, one line to ask at the bottom.
struct Home: View {
    @Bindable var remote: Remote
    @Bindable var phone: Phone
    @AppStorage("side") private var side = Side.mac
    @State private var ear = Ear()
    @State private var text = ""
    @State private var spoken = false
    @State private var typing = false
    @State private var full = false
    @State private var settings = false
    @FocusState private var focused: Bool
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var phase

    private var live: Bool { side == .mac && remote.stage == .ready }

    var body: some View {
        Group {
            if live, full || (height == .compact && !focused) { FullScreen(remote: remote, close: full ? { show(full: false) } : nil) } else { page }
        }
        .animation(still ? nil : .spring(duration: 0.35), value: side)
        .animation(still ? nil : .spring(duration: 0.35), value: phone.working)
        .animation(still ? nil : .spring(duration: 0.35), value: ear.listening)
        .sheet(isPresented: $settings) { SettingsView(remote: remote, phone: phone).covered() }
        .sheet(item: Binding(get: { phone.question }, set: { if $0 == nil { phone.settle(nil) } })) { QuestionSheet(question: $0, phone: phone).covered() }
        .onAppear { remote.showing = side == .mac }
        .onChange(of: side) { _, new in
            ear.cancel()
            focused = false
            typing = false
            text = ""
            remote.showing = new == .mac
        }
        .onChange(of: remote.stage) { typing = false; if remote.stage != .ready { show(full: false) } }
        .onChange(of: phase) { if phase != .active { ear.cancel() } }
        // A question must never be hidden behind Settings.
        .onChange(of: phone.question) { if phone.question != nil { settings = false } }
        .task(id: remote.notice) {
            guard remote.notice != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { remote.notice = nil }
        }
    }

    private var page: some View {
        VStack(spacing: 0) {
            top
            Group {
                if ear.listening { Hearing(words: ear.words) } else if side == .phone { PhonePane(phone: phone, ask: { send($0) }, settings: { settings = true }) } else {
                    switch remote.stage {
                    case .pairing: PairView(remote: remote)
                    case .locked: LockView(remote: remote)
                    case .ready: MacPane(remote: remote, typing: $typing, focused: focused, keyboard: { typing.toggle(); focused = typing }, full: { show(full: true) })
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if live || (side == .phone && (phone.need == nil || phone.request != nil)) { bottom }
        }
        .background(Color(.systemBackground))
    }

    // MARK: Top

    private var top: some View {
        HStack {
            circle("slider.horizontal.3", "Settings") { focused = false; settings = true }
            Spacer()
            HStack(spacing: 0) { half("Mac", .mac); half("iPhone", .phone) }
                .padding(4).background(Color(.secondarySystemBackground), in: .capsule)
                .accessibilityElement(children: .contain).accessibilityLabel("What to control")
                .disabled(phone.working)
            Spacer()
            circle("square.and.pencil", "New conversation") {
                ear.cancel()
                text = ""
                side == .mac ? remote.fresh() : phone.fresh()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    private func circle(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44).background(Color(.secondarySystemBackground), in: .circle)
        }
        .foregroundStyle(.primary).accessibilityLabel(name)
    }
    private func half(_ title: String, _ value: Side) -> some View {
        Button { side = value } label: {
            Text(title).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minWidth: 76, minHeight: 36)
                .background { if side == value { Capsule().fill(Color(.systemBackground)).shadow(color: .black.opacity(0.08), radius: 3, y: 1) } }
                .contentShape(.capsule)
        }
        .foregroundStyle(side == value ? .primary : .secondary)
        .accessibilityAddTraits(side == value ? .isSelected : [])
    }

    // MARK: Bottom

    @ViewBuilder private var bottom: some View {
        VStack(spacing: 8) {
            if let problem = ear.problem { Text(problem).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if ear.listening {
                Button { ear.finish() } label: { Meter(level: ear.level).frame(maxWidth: .infinity, minHeight: 56).background(Color(.secondarySystemBackground), in: .capsule) }
                    .accessibilityLabel("Finish speaking").accessibilityIdentifier("finish")
            } else if side == .phone, phone.working {
                Busy(title: phone.paused ? "Paused" : "Working", go: phone.paused ? { phone.settle("yes") } : nil) { phone.stop() }
            } else if side == .mac, remote.asking {
                Busy(title: "Working", go: nil) { Task { await remote.stopSkydive() } }
            } else { composer }
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
    }

    private var composer: some View {
        HStack(spacing: 6) {
            TextField(side == .phone ? "Ask or type" : typing ? "Type on your Mac" : "Ask Skydive", text: $text)
                .focused($focused).submitLabel(.send).onSubmit { send(text) }
                .autocorrectionDisabled(typing).textInputAutocapitalization(typing ? .never : .sentences)
                .padding(.leading, 20).frame(minHeight: 56).accessibilityIdentifier("line")
            Button { empty ? listen() : send(text) } label: {
                Image(systemName: empty ? "mic.fill" : "arrow.up").font(.system(size: 18, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(Color(.systemBackground)).frame(width: 44, height: 44).background(Color.primary, in: .circle)
            }
            .padding(.trailing, 6).accessibilityLabel(empty ? "Speak" : "Send").accessibilityIdentifier("send")
        }
        .background(Color(.secondarySystemBackground), in: .capsule)
        .onChange(of: text) { if focused { spoken = false } }
    }
    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func listen() {
        focused = false
        Task {
            await ear.start { said in
                spoken = true
                if typing { text = said } else { send(said, spoken: true) }
            }
        }
    }

    private func send(_ wanted: String, spoken: Bool = false) {
        let line = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if side == .phone {
            guard phone.need == nil else { return }
            focused = false
            text = ""
            phone.start(line, spoken: spoken) { await remote.end() }
            return
        }
        guard line.utf16.count <= 1000 else { remote.notice = "Use up to 1,000 characters."; return }
        Task {
            let sent: Bool
            if typing { sent = await remote.input(InputEvent(type: "text", text: wanted)) } else {
                focused = false
                sent = await remote.ask(line)
            }
            if sent, text == wanted { text = "" } else if !sent, text.isEmpty, !typing { text = line }
        }
    }

    private func show(full: Bool) {
        guard self.full != full else { return }
        self.full = full
        focused = false
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: full ? .landscape : .portrait))
    }
}

/// The composer while something is running. Stop is always the same place and size.
private struct Busy: View {
    let title: String
    let go: (() -> Void)?
    let stop: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            if go == nil { ProgressView().accessibilityHidden(true) }
            Text(title).font(.body.weight(.medium))
            Spacer()
            if let go { Button("Continue", action: go).font(.body.weight(.semibold)).frame(minHeight: 44).padding(.trailing, 6) }
            Button(action: stop) {
                Label("Stop", systemImage: "stop.fill").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(minHeight: 44).background(.red, in: .capsule)
            }
            .accessibilityIdentifier("stop")
        }
        .padding(.leading, 20).padding(.trailing, 6).frame(minHeight: 56)
        .background(Color(.secondarySystemBackground), in: .capsule)
    }
}

private struct Hearing: View {
    let words: String
    var body: some View {
        ScrollView {
            Text(words.isEmpty ? "Listening…" : words).font(.system(.title, weight: .semibold))
                .foregroundStyle(words.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .defaultScrollAnchor(.bottom).accessibilityIdentifier("heard")
    }
}

private struct Meter: View {
    let level: Double
    private static let shape = [0.35, 0.6, 0.85, 1, 0.8, 0.95, 0.6, 0.8, 0.4]
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Self.shape.indices, id: \.self) { index in
                Capsule().fill(.tint).frame(width: 4, height: 6 + 26 * level * Self.shape[index])
            }
        }
        .animation(.linear(duration: 0.1), value: level)
    }
}

/// A request, on the right like a sent message.
struct Bubble: View {
    let text: String
    var body: some View {
        Text(text).padding(.horizontal, 16).padding(.vertical, 10).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 48)
            .accessibilityLabel("You asked: \(text)")
    }
}
