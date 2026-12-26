import AppKit
import Combine
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Tracks the private Tailscale address and the pairing code on screen.
@MainActor
final class PrivateLink: ObservableObject {
    @Published private(set) var state = Tailscale.State.checking
    @Published private(set) var working = false
    @Published private(set) var code: String?
    let gate: Gate

    init(gate: Gate) { self.gate = gate }

    private func apply(_ next: Tailscale.State, asked: Bool = false) {
        // Without a confirmed owner the gate refuses every request. A brief
        // failure to answer, or a Connect that got no further than Tailscale's
        // reply, keeps the last confirmed owner.
        let keep = switch next {
        case .failed, .consent: true
        default: false
        }
        let shown = asked ? next : Tailscale.merge(state, next, owned: gate.owner != nil)
        if !keep { gate.owner = next.owner }
        if state != shown { state = shown }
        if gate.owner == nil { hideCode() }
    }
    func refresh() {
        guard !working else { return }
        working = true
        Task {
            apply(await Tailscale.inspect())
            working = false
        }
    }
    func connect() {
        guard !working else { return }
        working = true
        Task {
            apply(await Tailscale.connect(), asked: true)
            working = false
        }
    }
    func disconnect() {
        guard !working else { return }
        working = true
        hideCode()
        Task {
            await Tailscale.disconnect()
            apply(await Tailscale.inspect(), asked: true)
            working = false
        }
    }
    func showCode() { code = gate.newCode() }
    func hideCode() {
        gate.clearCode()
        code = nil
    }
    /// The code disappears once it is used, expires or has too many wrong tries.
    func check() {
        if code != nil, !gate.codeIsLive() { code = nil }
    }
}

struct PairView: View {
    @ObservedObject var link: PrivateLink
    let paired: [Gate.Device]
    let web: Bool
    let remove: (UUID) -> Void

    private static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }

    private func step(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var connection: some View {
        switch link.state {
        case .checking:
            step("Private connection", "Checking Tailscale…")
        case .missing:
            HStack {
                step("Get Tailscale", "Install it on this Mac and your iPhone, and sign in to the same account on both.")
                Spacer()
                Link("Download", destination: URL(string: "https://tailscale.com/download")!)
            }
        case .unverified:
            step("Can’t verify Tailscale", "Install the official app from tailscale.com or the App Store in Applications.")
        case .signedOut:
            HStack {
                step("Sign in to Tailscale", "Open Tailscale on this Mac, sign in and turn it on.")
                Spacer()
                Button("Open Tailscale") { NSWorkspace.shared.open(Tailscale.app) }
            }
        case .tagged:
            step("Use a personal Tailscale sign-in", "This Mac is a tagged device, so Remote can’t tell who owns it.")
        case .ready:
            HStack {
                step("Create your private address", "Only your own Tailscale devices can open it.")
                Spacer()
                Button("Connect") { link.connect() }.disabled(link.working)
            }
        case .consent(let url):
            HStack {
                step("Turn on HTTPS in Tailscale", "Approve it once in your browser, then choose Connect.")
                Spacer()
                Button("Approve…") { NSWorkspace.shared.open(url) }
                Button("Connect") { link.connect() }.disabled(link.working)
            }
        case .portTaken:
            step("Port \(String(Tailscale.port)) is in use", "Another Tailscale Serve setup uses this port. Turn it off, then reopen this window.")
        case .publicFunnel:
            step("This address is public", "Turn off Tailscale Funnel for port \(String(Tailscale.port)). Remote refuses public access.")
        case .failed(let problem):
            HStack {
                step("Tailscale problem", problem)
                Spacer()
                Button("Try again") { link.connect() }.disabled(link.working)
            }
        case .serving(let owner):
            serving(Tailscale.address(owner))
        }
    }

    private func serving(_ address: String) -> some View {
        HStack(alignment: .top, spacing: 18) {
            // The part after # never leaves the phone when a browser opens the address.
            if let image = Self.qr(address + (link.code.map { "/#1." + $0 } ?? "")), web || link.code != nil {
                Image(nsImage: image).interpolation(.none).resizable()
                    .frame(width: 124, height: 124)
                    .padding(6).background(.white, in: .rect(cornerRadius: 10))
                    .accessibilityLabel("QR code for \(address)")
            }
            VStack(alignment: .leading, spacing: 8) {
                step("Pair your iPhone", link.code == nil ? "Choose Pair iPhone, then scan the code in the Skydive Remote app." :
                    "In the Skydive Remote app, choose Scan code on Mac." + (web ? " No app? Scan with the camera and type the code in Safari." : ""))
                Text(address).font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
                if let code = link.code {
                    Text("\(code.prefix(4))-\(code.suffix(4))")
                        .font(.system(size: 26, weight: .semibold, design: .monospaced))
                    Text("Works once, for 5 minutes. Don’t share it or the QR code.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Pair iPhone") { link.showCode() }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            connection
            ForEach(paired, id: \.id) { device in
                HStack {
                    Label("\(device.name), paired \(device.paired.formatted(date: .abbreviated, time: .shortened))",
                          systemImage: "iphone")
                    Spacer()
                    Button("Remove") { remove(device.id) }
                }.font(.callout)
            }
        }
    }
}
