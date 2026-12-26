import SwiftUI
import Combine

/// Reads and changes the switches at the bottom of the window.
@MainActor
struct SetupChoices {
    let remembers: () -> Bool
    let setRemembers: (Bool) -> Void
    let opens: () -> Bool
    let setOpens: (Bool) -> Void
    let web: () -> Bool
    let setWeb: (Bool) -> Void
}

@MainActor
struct SetupView: View {
    let router: Router
    @ObservedObject var link: PrivateLink
    let access: () -> Void
    let share: () -> Void
    let resume: () -> Void
    let control: () -> Void
    let choices: SetupChoices

    private final class Status: ObservableObject {
        @Published var trusted = false
        @Published var recording = false
        @Published var sharing = false
        @Published var enabled = true
        @Published var running = false
        @Published var busy = false
        @Published var devices = [MacInput]()
        @Published var input: MacInput?
        @Published var failed = false
        @Published var controlling = false
        @Published var paired = [Gate.Device]()
        @Published var remembers = false
        @Published var opens = false
        @Published var web = true
        @Published var app = false
    }
    @StateObject private var status = Status()
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private func check() {
        status.trusted = AXIsProcessTrusted()
        status.recording = CGPreflightScreenCaptureAccess()
        status.sharing = router.sharing
        status.enabled = router.enabled
        status.running = router.sky.process != nil
        status.busy = router.voice.busy
        status.devices = MacInput.available
        let id = MacInput.currentID
        status.input = status.devices.first { $0.id == id }
        status.controlling = router.controlling
        if status.paired != router.gate.paired { status.paired = router.gate.paired }
        status.remembers = choices.remembers()
        status.opens = choices.opens()
        status.web = choices.web()
        status.app = !router.gate.registered.isEmpty
        link.check()
    }

    private func row<Actions: View>(_ symbol: String, _ title: String, _ detail: String,
                                    ready: Bool, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 14) {
            Image(systemName: ready ? "checkmark.circle.fill" : symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(ready ? Color.green : Color.indigo)
                .frame(width: 36, height: 36)
                .background((ready ? Color.green : Color.indigo).opacity(0.1), in: .rect(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            actions()
        }
        .padding(.vertical, 13)
    }

    private func choice(_ title: String, _ detail: String?, _ value: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { value }, set: { set($0); check() })) {
            Text(title)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }.toggleStyle(.checkbox)
    }

    @ViewBuilder private var inputMenu: some View {
        if status.devices.contains(where: { $0.isLoopback }) {
            Menu("Choose input") {
                ForEach(status.devices) { device in
                    Button {
                        guard !router.voice.busy else { return }
                        status.failed = !device.select()
                        check()
                    } label: {
                        if device == status.input { Label(device.name, systemImage: "checkmark") }
                        else { Text(device.name) }
                    }
                }
            }
            .fixedSize()
            .disabled(status.busy)
        } else {
            Link("Get BlackHole", destination: URL(string: "https://existential.audio/blackhole/")!)
        }
    }

    private var inputHint: String {
        if status.failed { return "Couldn’t switch inputs. Try System Settings → Sound → Input." }
        if status.busy { return "Mute your phone before switching inputs." }
        if status.input?.isLoopback == true { return "Reopen Skydive after switching. Restore your usual mic here when done." }
        return "Select BlackHole 2ch for phone audio. This changes the microphone for all apps using the default input."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "iphone").font(.largeTitle).foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Set up your Mac").font(.title.bold())
                    Text("Choose the features you want to use on your iPhone.").foregroundStyle(.secondary)
                }
                Spacer()
                if !status.enabled { Button("Resume Remote") { resume(); check() } }
            }
            VStack(spacing: 0) {
                row("display", "Main display", status.sharing ? "Your paired phone can view the entire screen, including notifications." :
                    (status.recording ? "Screen Recording allowed. Sharing is off." : "Allow Screen Recording to preview your main display."),
                    ready: status.sharing && status.recording) {
                    Button(status.sharing ? "Stop sharing" : (status.recording ? "Share display" : "Allow & share")) {
                        share()
                        check()
                    }.disabled(!status.enabled)
                }
                Divider()
                row("hand.tap", "Accessibility", status.trusted ? "Remote can start voice and press Stop." :
                    "Let Remote start voice and press Stop in Skydive.", ready: status.trusted) {
                    if !status.trusted { Button("Allow access", action: access) }
                }
                Divider()
                row("cursorarrow.rays", "Touch control", status.controlling ?
                    "Your phone can click and type in any app. Turns off after 30 idle minutes." :
                    "Let your paired phone click, scroll and type on this Mac.",
                    ready: status.controlling && status.trusted) {
                    Button(status.controlling ? "Turn off" : "Allow") { control(); check() }
                        .disabled(!status.enabled || (!status.trusted && !status.controlling))
                }
                Divider()
                row("mic", "Voice (optional): " + (status.input?.name ?? "Mac input"), inputHint, ready: status.input?.isLoopback == true) {
                    inputMenu
                }
                Divider()
                row("waveform", "Skydive", status.running ? "Running. Keep the launcher open with an empty draft." :
                    "Open Skydive in ChatGPT and allow its microphone when asked.", ready: status.running) {
                    if !status.running, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
                        Button("Open ChatGPT") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .background(.background, in: .rect(cornerRadius: 16))
            if !status.trusted || !status.recording {
                HStack {
                    Text("Already allowed? Check the app in Settings and reopen Remote.")
                    Spacer()
                    Button("Show app in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }.buttonStyle(.link)
                }.font(.caption).foregroundStyle(.secondary)
            }
            PairView(link: link, paired: status.paired, web: status.web) { router.unpair($0); check() }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                choice("Remember paired iPhones", "The iPhone app stays paired after Remote restarts. It still needs Face ID each time.",
                       status.remembers, choices.setRemembers)
                choice("Open at login", nil, status.opens, choices.setOpens)
                choice("Allow web page", status.app && status.web ? "Your iPhone app is paired, so you can turn this off." :
                    "Lets Safari pair with a code. The app is safer because it needs Face ID.", status.web, choices.setWeb)
            }
        }
        .padding(24)
        .frame(width: 560)
        .fixedSize()
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: check)
        .onReceive(timer) { _ in if NSApp.keyWindow != nil { check() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
    }
}
