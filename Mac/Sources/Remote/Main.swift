import AppKit
import SwiftUI
import NIOCore
import ServiceManagement

@main
@MainActor
final class Companion: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let gate: Gate
    private let router: Router
    private let link: PrivateLink
    private let memory = Memory()
    private var ticks = 0
    private var shown = ""
    private var server: Channel?
    private var setupWindow: NSWindow?

    override init() {
        let demo = CommandLine.arguments.contains("--demo")
        gate = Gate(demo: demo)
        router = Router(demo: demo, gate: gate)
        link = PrivateLink(gate: gate)
        super.init()
    }

    static func main() {
        let delegate = Companion()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            server = try listen(gate: gate, router: router, port: router.demo ? 0 : 8787)
            if router.demo {
                print("\(server!.localAddress!.port!) demo")
                fflush(stdout)
                return
            }
            loadChoices()
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            refresh()
            link.refresh()
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            if !UserDefaults.standard.bool(forKey: "hasShownSetup") {
                setup()
            }
        } catch {
            if router.demo { exit(1) }
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) { router.voice.reset() }

    private func tick() {
        ticks += 1
        router.expireControl()
        link.check()
        // Notice a changed Tailscale account, or a phone that paired or left.
        if ticks % 60 == 0 { link.refresh() }
        if shown != signature { refresh() }
    }
    private var signature: String {
        "\(router.enabled)\(router.sharing)\(router.controlling)\(router.viewing)" +
            gate.paired.map(\.id.uuidString).joined()
    }

    private func refresh() {
        shown = signature
        item.button?.title = !router.enabled ? "Remote • Paused" : 
            (router.viewing ? "Remote • Viewing" :
                (router.controlling ? "Remote • Control" : (router.sharing ? "Remote • Screen" : "Remote")))
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector?) {
            let row = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            row.target = self
        }
        add("Set Up & Pair iPhone…", #selector(setup))
        if !gate.paired.isEmpty { add("Unpair All Phones", #selector(unpairAll)) }
        add("Allow Accessibility…", #selector(access))
        add(router.sharing ? "Stop Sharing Main Display" : "Share Main Display", #selector(share))
        add(router.controlling ? "Stop Touch Control" : "Allow Touch Control", #selector(control))
        if router.sharing {
            let picker = NSMenu(title: "Hide Window from Preview")
            picker.delegate = self
            menu.addItem(withTitle: picker.title, action: nil, keyEquivalent: "").submenu = picker
        }
        menu.addItem(.separator())
        add(router.enabled ? "Pause Remote" : "Resume Remote", #selector(toggle))
        if case .serving = link.state { add("Turn Off Private Address", #selector(disconnect)) }
        add(UserDefaults.standard.bool(forKey: "rememberPhones") ? "Quit" : "Quit and Unpair", #selector(quit))
        item.menu = menu
    }

    // Some embedded web views keep their own window title. Offer a local,
    // session-only override without sending the window list to the phone.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func choice(_ label: String, _ window: PreviewWindow?) {
            let row = menu.addItem(withTitle: label, action: #selector(hideWindow(_:)), keyEquivalent: "")
            row.target = self
            row.representedObject = window
            row.state = router.hiddenWindow == window ? .on : .off
        }
        choice("Automatic only", nil)
        guard router.sharing,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return }
        menu.addItem(.separator())
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let app = info[kCGWindowOwnerName as String] as? String,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 150, rect.height >= 100,
                  rect.intersects(CGDisplayBounds(CGMainDisplayID())) else { continue }
            let title = info[kCGWindowName as String] as? String ?? ""
            let detail = title.isEmpty ? "\(Int(rect.width)) × \(Int(rect.height))" : String(title.prefix(52))
            choice("\(app) — \(detail)", PreviewWindow(pid: pid, id: id))
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        // The menu action still needs the selected item while AppKit dispatches it.
        DispatchQueue.main.async { menu.removeAllItems() }
    }

    @objc private func hideWindow(_ sender: NSMenuItem) {
        guard router.sharing else { return }
        router.hiddenWindow = sender.representedObject as? PreviewWindow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !router.demo { setup() }
        return true
    }

    @objc private func setup() {
        if setupWindow == nil {
            let view = SetupView(router: router, link: link, access: access, share: share, resume: { [weak self] in
                if self?.router.enabled == false { self?.toggle() }
            }, control: control, choices: choices)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Skydive Remote"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            setupWindow = window
            UserDefaults.standard.set(true, forKey: "hasShownSetup")
        }
        link.refresh()
        NSApp.activate(ignoringOtherApps: true)
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func access() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }
    @objc private func share() {
        guard router.enabled else { setup(); return }
        if router.sharing {
            router.sharing = false
        } else if CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() {
            router.sharing = true
        } else {
            setup()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        refresh()
    }
    @objc private func control() {
        guard router.enabled else { setup(); return }
        router.controlling.toggle()
        if router.controlling, !AXIsProcessTrusted() { access() }
        refresh()
    }
    @objc private func toggle() {
        router.generation += 1
        router.enabled.toggle()
        router.voice.reset()
        router.sharing = false
        router.controlling = false
        refresh()
    }
    @objc private func unpairAll() {
        for device in gate.paired { router.unpair(device.id) }
        gate.clearCode()
        refresh()
    }
    @objc private func disconnect() {
        unpairAll()
        link.disconnect()
    }
    // MARK: Choices kept between launches. None applies in demo mode.

    private func loadChoices() {
        let saved = UserDefaults.standard
        if saved.object(forKey: "allowWebPage") != nil { gate.allowsWeb = saved.bool(forKey: "allowWebPage") }
        if saved.bool(forKey: "rememberPhones") {
            gate.restore(memory.load())
            remember(true)
        }
    }
    private func remember(_ on: Bool) {
        guard on else { return gate.changed = nil }
        let memory = memory
        gate.changed = { phones in _ = memory.save(phones) }
    }
    private var choices: SetupChoices {
        SetupChoices(
            remembers: { UserDefaults.standard.bool(forKey: "rememberPhones") },
            setRemembers: { [weak self] on in
                guard let self else { return }
                let saved = on ? memory.save(gate.registered) : false
                if !on { memory.clear() }
                UserDefaults.standard.set(saved, forKey: "rememberPhones")
                remember(saved)
            },
            opens: { SMAppService.mainApp.status == .enabled },
            setOpens: { [weak self] on in self?.openAtLogin(on) },
            web: { [gate] in gate.allowsWeb },
            setWeb: { [weak self] on in
                UserDefaults.standard.set(on, forKey: "allowWebPage")
                self?.gate.allowsWeb = on
                self?.router.voice.reset()
            })
    }
    private func openAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { NSAlert(error: error).runModal() }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
