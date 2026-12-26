import SwiftUI
import AVFoundation
import VisionKit

struct PairView: View {
    let remote: Remote
    @State private var address: Address?
    @State private var typed = ""
    @State private var code = ""
    @State private var scanning = false
    @State private var typing = !DataScannerViewController.isSupported
    @State private var wrong = false
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: "macbook.and.iphone")
                    .font(.system(size: 64, weight: .light)).foregroundStyle(.secondary).padding(.top, 32)
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text("Connect to your Mac").font(.largeTitle.bold()).multilineTextAlignment(.center)
                    Text(address == nil
                        ? "On your Mac, click **Remote** next to the clock, choose **Set Up & Pair iPhone**, then **Pair iPhone**."
                        : "Enter the code shown on your Mac.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                if remote.busy {
                    ProgressView("Connecting…").padding()
                } else if let address {
                    TextField("ABCD-2345", text: $code)
                        .font(.system(.title, design: .monospaced).weight(.semibold)).multilineTextAlignment(.center)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().focused($focused)
                        .padding().background(.quaternary, in: .rect(cornerRadius: 16))
                        .accessibilityLabel("Pairing code").accessibilityIdentifier("code")
                        .onSubmit(connect)
                    Button(action: connect) { Text("Connect").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).disabled(Proof.clean(code: code).count < 4)
                    Text(address.host).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    Button("Use a different Mac") { self.address = nil; code = "" }.font(.footnote)
                } else {
                    if DataScannerViewController.isSupported {
                        Button { scanning = true } label: {
                            Label("Scan code on Mac", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent)
                    }
                    if typing {
                        TextField("your-mac.example.ts.net", text: $typed)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .padding().background(.quaternary, in: .rect(cornerRadius: 16))
                            .accessibilityLabel("Private address").accessibilityIdentifier("address")
                            .onSubmit { choose(typed) }
                        Button { choose(typed) } label: { Text("Continue").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).disabled(typed.isEmpty)
                    } else {
                        Button("Type it instead") { typing = true }
                    }
                }
                if wrong {
                    ProblemView(problem: Problem("That isn’t your Mac’s code", "Use the QR code or address shown by Remote on your Mac.", "qrcode"))
                } else if let problem = remote.problem { ProblemView(problem: problem) }
                Label("Only your own Tailscale devices can reach your Mac.", systemImage: "lock.fill")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .controlSize(.large).padding(24).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $scanning) {
            ScannerView { text in
                scanning = false
                choose(text)
            }
        }
    }

    private func choose(_ text: String) {
        let found = Address.parse(text)
        wrong = found == nil
        guard let found else { return }
        if let code = found.code {
            Task { await remote.pair(found, code: code) }
        } else {
            address = found
            focused = true
        }
    }
    private func connect() {
        guard let address, Proof.clean(code: code).count >= 4 else { return }
        let code = code
        self.code = ""
        Task { await remote.pair(address, code: code) }
    }
}

struct ProblemView: View {
    let problem: Problem
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: problem.symbol).font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(problem.title).font(.headline)
            Text(problem.fix).font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).accessibilityElement(children: .combine).accessibilityIdentifier("problem")
    }
}

private struct ScannerView: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var blocked = false

    var body: some View {
        NavigationStack {
            Group {
                if blocked {
                    ContentUnavailableView("Camera is off", systemImage: "camera",
                        description: Text("Allow the camera for Skydive Remote in iPhone Settings, or type the address instead."))
                } else { Scanner(found: found, blocked: $blocked).ignoresSafeArea(edges: .bottom) }
            }
            .navigationTitle("Scan code on Mac").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    @Binding var blocked: Bool

    func makeCoordinator() -> Coordinator { Coordinator(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            do { try scanner.startScanning() } catch { blocked = true }
        }
        return scanner
    }
    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private var found: ((String) -> Void)?
        init(_ found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard let text = code.payloadStringValue, let found else { continue }
                self.found = nil
                found(text)
            }
        }
    }
}
