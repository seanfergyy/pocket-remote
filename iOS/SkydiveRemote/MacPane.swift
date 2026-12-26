import SwiftUI

struct LockView: View {
    let remote: Remote
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 20) {
            if let problem = remote.problem { ProblemView(problem: problem) } else {
                Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(remote.busy ? "Connecting to your Mac…" : "Your Mac is locked here").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
            }
            Button { Task { await remote.unlock() } } label: {
                Text(remote.problem == nil ? "Unlock" : "Try Again").font(.body.weight(.semibold)).foregroundStyle(Color(.systemBackground))
                    .padding(.horizontal, 28).frame(minHeight: 50).background(Color.primary, in: .capsule)
            }
            .disabled(remote.busy).opacity(remote.busy ? 0.4 : 1)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: phase == .active) { if phase == .active { await remote.greet() } }
    }
}

struct MacPane: View {
    let remote: Remote
    @Binding var typing: Bool
    let focused: Bool
    let keyboard: () -> Void
    let full: () -> Void

    private static let keys: [(String, String, Bool)] = [
        ("Return", "return", false), ("Delete", "delete", false), ("Esc", "escape", false), ("Tab", "tab", false),
        ("←", "left", false), ("↑", "up", false), ("↓", "down", false), ("→", "right", false),
        ("⌘A", "a", true), ("⌘C", "c", true), ("⌘V", "v", true), ("⌘Z", "z", true)
    ]

    var body: some View {
        VStack(spacing: 12) {
            Picture(remote: remote, card: true).layoutPriority(1)
            if typing { keys } else if !focused {
                HStack(spacing: 8) {
                    tool("Touch", "hand.tap", on: remote.controlling) { remote.controlling.toggle() }.disabled(remote.link != .live)
                    tool("Keyboard", "keyboard", on: false, keyboard)
                    tool("Full Screen", "arrow.up.left.and.arrow.down.right", on: false, full).disabled(remote.link != .live)
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            if typing { Button(action: keyboard) { Text("Done typing").font(.subheadline).padding(.horizontal, 24).frame(minHeight: 44).contentShape(.rect) } }
            if remote.request != nil || remote.notice != nil { said.frame(minHeight: 60) } else { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 16)
    }

    private var said: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let request = remote.request, !focused { Bubble(text: request) }
                if let text = remote.notice ?? remote.reply { Text(text).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("notice") }
                // Skydive can still be busy on the Mac after it has answered.
                if remote.request != nil, !remote.asking {
                    Button { Task { await remote.stopSkydive() } } label: { Text("Stop Skydive").font(.footnote.weight(.semibold)).padding(.trailing, 24).frame(minHeight: 44).contentShape(.rect) }.tint(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var keys: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(Self.keys, id: \.0) { label, key, command in
                    Button { Task { await remote.input(InputEvent(type: "key", key: key, command: command)) } } label: {
                        Text(label).font(.subheadline.weight(.medium)).padding(.horizontal, 14).frame(minWidth: 44, minHeight: 44)
                            .background(Color(.secondarySystemBackground), in: .capsule)
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
    }

    private func tool(_ title: String, _ symbol: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 18)).frame(height: 22)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, minHeight: 56).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain).accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }.accessibilityLabel(title).accessibilityValue(on ? "On" : "")
    }
}

struct FullScreen: View {
    let remote: Remote
    let close: (() -> Void)?

    var body: some View {
        Picture(remote: remote).ignoresSafeArea().background(.black)
            .overlay(alignment: .topTrailing) { if let close { button("xmark", "Leave full screen", on: false, close) } }
            .overlay(alignment: .bottomTrailing) {
                button(remote.controlling ? "hand.tap.fill" : "hand.tap", "Touch", on: remote.controlling) { remote.controlling.toggle() }
                    .disabled(remote.link != .live).accessibilityValue(remote.controlling ? "On" : "Off")
            }
            .overlay(alignment: .bottomLeading) {
                if remote.request != nil { button("stop.fill", "Stop Skydive", on: false) { Task { await remote.stopSkydive() } }.tint(.red) }
            }
            .overlay(alignment: .top) {
                if let notice = remote.notice { Text(notice).font(.callout).padding(12).background(.regularMaterial, in: .capsule).padding(8).accessibilityIdentifier("notice") }
            }
            .statusBarHidden()
    }
    private func button(_ symbol: String, _ name: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).frame(width: 48, height: 48)
                .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.regularMaterial), in: .circle)
        }
        .foregroundStyle(.primary).padding(12).accessibilityLabel(name)
    }
}

/// The only view that reads the picture. Anything else that did would be
/// redrawn with every frame, which stops menus and buttons from responding.
private struct Picture: View {
    let remote: Remote
    /// A rounded card as large as the picture, not the whole space.
    var card = false
    var body: some View {
        if let image = remote.image {
            let view = ScreenView(remote: remote, image: image, controlling: remote.controlling)
            if card { view.aspectRatio(image.size, contentMode: .fit).clipShape(.rect(cornerRadius: 20)) } else { view }
        } else {
            Group {
                if case .problem(let problem) = remote.link { ProblemView(problem: problem) } else { ProgressView("Connecting to your Mac…") }
            }
            .padding().frame(maxWidth: .infinity, minHeight: 220, maxHeight: card ? nil : .infinity).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: card ? 20 : 0))
        }
    }
}
