import AppKit
import SwiftUI
import NetSwitchCore
import Darwin

@main
struct NetSwitchMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = Controller()
    private var window: NSWindow?
    private var item: NSStatusItem?
    private let display = MenuDisplay()
    private var lock: Int32 = -1
    private static let reopen = Notification.Name("org.netswitch.NetSwitch.reopen")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetSwitch", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(remoteReopen), name: Self.reopen, object: nil)
            lock = open(directory.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard lock >= 0 else { throw Failure(L("Could not establish the single-instance lock.")) }
            if flock(lock, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK else { throw Failure(L("Could not establish the single-instance lock.")) }
                if let id = Bundle.main.bundleIdentifier {
                    NSRunningApplication.runningApplications(withBundleIdentifier: id)
                        .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier })?
                        .activate(options: [.activateIgnoringOtherApps])
                }
                DistributedNotificationCenter.default().postNotificationName(Self.reopen, object: nil, userInfo: nil, deliverImmediately: true)
                NSApp.terminate(nil)
                return
            }
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        model.onUpdate = { [weak self] in self?.updateAppearance() }
        model.start()
        updateAppearance()
        if model.recoveryBlocked {
            showSettings()
            DispatchQueue.main.async { self.model.reviewRecovery() }
        } else if !SMAppServiceHint.startedAtLogin { showSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }
    func applicationDidBecomeActive(_ notification: Notification) { model.health() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.busy else {
            model.problem = L("Wait for the current network operation to finish before quitting.")
            showSettings()
            return .terminateCancel
        }
        return .terminateNow
    }

    @objc private func remoteReopen() { showSettings() }
    @objc func showSettings() {
        model.health()
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 595),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            panel.title = L("NetSwitch Settings")
            let hosting = NSHostingView(rootView: SettingsView(model: model))
            // Keep the user-sized window when SwiftUI swaps onboarding and settings.
            hosting.sizingOptions = []
            panel.contentView = hosting
            panel.setContentSize(NSSize(width: 790, height: 595))
            panel.minSize = NSSize(width: 730, height: 545)
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { sender.orderOut(nil); return false }

    private func updateAppearance() {
        let policy: NSApplication.ActivationPolicy = model.backup.preferences.showDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if window?.isVisible == true {
                NSApp.activate(ignoringOtherApps: true)
                window?.makeKeyAndOrderFront(nil)
            }
        }
        updateMenu()
    }

    private func updateMenu() {
        let preferences = model.backup.preferences
        guard preferences.menuVisible else {
            display.stop()
            if let item { NSStatusBar.system.removeStatusItem(item); self.item = nil }
            return
        }
        if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        let symbol = model.pause != .off ? "pause.circle" : (model.matched ? "wifi.circle.fill" : "wifi")
        if let button = item?.button {
            display.configure(button, icon: preferences.showMenu ? symbol : nil,
                              location: preferences.showMenuLocation ? (model.current?.name ?? "—") : nil,
                              speed: preferences.showMenuSpeed)
        }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector? = nil) -> NSMenuItem {
            let row = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            row.target = self
            row.isEnabled = action != nil
            return row
        }
        _ = add(F("Wi-Fi: %@", model.network.ssid ?? "—"))
        _ = add(F("Location: %@", model.current?.name ?? "—"))
        var placedApply = false
        if let (status, resolution) = model.menuStatus {
            _ = add(status)
            switch resolution {
            case .recovery: _ = add(L("Review Recovery…"), #selector(reviewRecovery))
            case .location: _ = add(L("Enable Location Access…"), #selector(enableLocation))
            case .rebind: _ = add(L("Rebind Locations…"), #selector(rebind))
            case .apply:
                _ = add(L("Apply Rules Now"), #selector(calibrate))
                placedApply = true
            case nil: break
            }
        }
        let remember = add(L("Add Rule for This Wi-Fi…"), #selector(rememberWiFi))
        menu.autoenablesItems = false
        remember.isEnabled = model.network.ssid != nil && model.current != nil
        menu.addItem(.separator())
        for location in model.locations {
            let row = add(location.name, #selector(selectLocation(_:)))
            row.isEnabled = !model.busy
            row.representedObject = location
            row.state = location.current ? .on : .off
        }
        menu.addItem(.separator())
        for mode in Pause.allCases {
            let row = add(L(mode.rawValue), #selector(selectPause(_:)))
            row.representedObject = mode
            row.state = model.pause == mode ? .on : .off
        }
        if !placedApply { _ = add(L("Apply Rules Now"), #selector(calibrate)) }
        _ = add(L("Open Settings…"), #selector(showSettings))
        _ = add(L("Quit NetSwitch"), #selector(quit))
        item?.menu = menu
    }
    @objc private func selectLocation(_ item: NSMenuItem) {
        if let location = item.representedObject as? Location { model.manual(location) }
    }
    @objc private func selectPause(_ item: NSMenuItem) {
        if let pause = item.representedObject as? Pause { model.setPause(pause) }
    }
    @objc private func rememberWiFi() {
        guard let ssid = model.network.ssid, let current = model.current else { return }
        let existing = model.backup.rules.first { $0.ssid == ssid }
        showSettings()
        model.ruleRequest = RuleEditorRequest(existing: existing, initialSSID: ssid, initialTarget: current.id)
    }
    @objc private func reviewRecovery() { showSettings(); model.reviewRecovery() }
    @objc private func enableLocation() { showSettings(); model.locationAction() }
    @objc private func rebind() { showSettings(); model.showRebind = true }
    @objc private func calibrate() { model.calibrate() }
    @objc private func quit() { NSApp.terminate(nil) }
}

private enum SMAppServiceHint {
    static var startedAtLogin: Bool {
        (NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: 0x70726f70)?.enumCodeValue == 0x6c6f6769)
    }
}
