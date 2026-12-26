import SwiftUI

@main
struct SkydiveRemoteApp: App {
    @State private var remote = Remote()
    @State private var phone = Phone()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Home(remote: remote, phone: phone)
                .tint(.blue)
                // While pairing, the code has to stay visible beside the helper's notification.
                .covered(unless: phone.fingerprint != nil)
                .onChange(of: phase) { _, new in
                    remote.phase(new)
                    if new == .active { Task { await phone.check() } }
                }
                // Coming back from the helper only means "look again". Nothing in the address is used.
                .onOpenURL { _ in Task { await phone.check() } }
        }
    }
}

/// Keeps the Mac's screen, requests and approvals out of the app switcher. Sheets need their own.
private struct Covered: ViewModifier {
    let unless: Bool
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content.overlay {
            if phase != .active, !unless || phase == .background {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(.systemBackground)).ignoresSafeArea()
                    .accessibilityHidden(true)
            }
        }
    }
}
extension View { func covered(unless: Bool = false) -> some View { modifier(Covered(unless: unless)) } }
