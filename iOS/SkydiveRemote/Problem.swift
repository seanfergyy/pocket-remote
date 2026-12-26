import Foundation

/// What is wrong, and the one thing that fixes it.
struct Problem: Equatable {
    let title: String
    let fix: String
    let symbol: String

    init(_ title: String, _ fix: String, _ symbol: String) {
        self.title = title
        self.fix = fix
        self.symbol = symbol
    }

    init(_ error: BridgeError) {
        switch error {
        case .offline where !Self.tailscaleIsOn:
            self.init("Tailscale is off", "Open the Tailscale app on this iPhone and turn it on.", "network.slash")
        case .offline:
            self.init("Can’t reach your Mac", "Wake your Mac and check that Remote is next to the clock.", "desktopcomputer.trianglebadge.exclamationmark")
        case .refused(_, let reason, let message):
            switch reason {
            case "locked": self.init("Your Mac is locked", "Unlock it to continue. This page reconnects by itself.", "lock.desktopcomputer")
            case "paused": self.init("Remote is paused", "On your Mac, click Remote and choose Resume Remote.", "pause.circle")
            case "sharing": self.init("Screen sharing is off", "On your Mac, click Remote and choose Share Main Display.", "rectangle.on.rectangle.slash")
            case "recording": self.init("Your Mac needs permission", "On your Mac, allow Skydive Remote under Screen & System Audio Recording, then reopen it.", "hand.raised")
            case "capture": self.init("No picture from your Mac", "Quit and reopen Remote on your Mac.", "rectangle.on.rectangle.slash")
            case "control": self.init("Touch control is off", "On your Mac, click Remote and choose Allow Touch Control.", "hand.tap")
            case "accessibility": self.init("Your Mac needs permission", "On your Mac, allow Skydive Remote under Accessibility.", "accessibility")
            case "unpaired": self.init("This iPhone isn’t paired any more", "Remote restarted, or this iPhone was removed. Scan a new code.", "iphone.slash")
            default: self.init("Your Mac said no", message, "exclamationmark.circle")
            }
        }
    }

    /// Tailscale addresses are in 100.64.0.0/10. Only tunnels count, because
    /// some mobile networks use the same range.
    private static var tailscaleIsOn: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return true
        #else
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return true }
        defer { freeifaddrs(list) }
        var item = list
        while let current = item?.pointee {
            item = current.ifa_next
            guard String(cString: current.ifa_name).hasPrefix("utun"), let address = current.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if ip >> 22 == 0x6440_0000 >> 22 { return true }
        }
        return false
        #endif
    }
}
