import AppKit
import CoreLocation
import CoreWLAN
import ServiceManagement
import SystemConfiguration
import UserNotifications
import NetSwitchCore

func L(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: key, table: nil) }
func F(_ key: String, _ args: CVarArg...) -> String { String(format: L(key), arguments: args) }

struct LogEntry: Identifiable {
    let id = UUID(), time = Date()
    let source: String, ssid: String?, message: String, error: Bool
    var line: String { "\(time.formatted()) | \(source) | \(ssid ?? "—") | \(message)" }
}

enum Pause: String, CaseIterable {
    case off = "Automatic switching on"
    case timed = "Pause for 30 minutes"
    case forever = "Pause until resumed"
}

@MainActor
final class Controller: NSObject, ObservableObject {
    @Published private(set) var backup = Backup()
    @Published private(set) var locations: [Location] = []
    @Published private(set) var network = NetworkState()
    @Published private(set) var entries: [LogEntry] = []
    @Published private(set) var pause = Pause.off
    @Published private(set) var locationAuth = CLAuthorizationStatus.notDetermined
    @Published private(set) var notificationAuth: UNAuthorizationStatus?
    @Published private(set) var requestingNotifications = false
    @Published private(set) var login = SMAppService.Status.notRegistered
    @Published private(set) var busy = false { didSet { changed() } }
    @Published private(set) var configRevision = 0
    @Published var problem: String?
    @Published var ruleRequest: RuleEditorRequest?
    @Published var showRecovery = false
    @Published var showRebind = false
    @Published private(set) var waitingForWiFi = false { didSet { if oldValue != waitingForWiFi { changed() } } }
    @Published private(set) var recovery: RecoveryJournal.Review?
    @Published private(set) var recoveryBlocked = false
    var onUpdate: (() -> Void)?

    private let wifi = CWWiFiClient.shared()
    private let locator = CLLocationManager()
    private let center = UNUserNotificationCenter.current()
    private let queue = DispatchQueue(label: "NetSwitch.system")
    private var store: SCDynamicStore?
    private var evaluation: Task<Void, Never>?
    private var wakeTimes: [TimeInterval] = []
    @Published private(set) var policy = SwitchPolicy()
    private var pauseEnd: Task<Void, Never>?
    private let fence = EvaluationFence()
    private var nextSnapshot = 0
    private var appliedSnapshot = 0
    private var pendingSource: String?
    private var lastAlert: String?
    private var observation: NSObjectProtocol?
    private var monitoring = false
    private let storageKey = "NetSwitch.Backup.v1"

    var current: Location? { locations.first(where: \.current) }
    var matched: Bool {
        guard let ssid = network.ssid, let current else { return false }
        return backup.rules.contains { $0.enabled && $0.ssid == ssid && $0.locationID == current.id }
    }

    func start() {
        if let data = UserDefaults.standard.data(forKey: storageKey) {
            do { backup = try Backup.read(data) }
            catch { log("Startup", L("Saved preferences could not be read."), error: true) }
        }
        inspectRecovery()
        center.delegate = self
        locator.delegate = self
        wifi.delegate = self
        startWiFiMonitoring()
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        store = SCDynamicStoreCreate(nil, "NetSwitch events" as CFString, { _, changedKeys, info in
            guard let info else { return }
            let owner = Unmanaged<Controller>.fromOpaque(info).takeUnretainedValue()
            let keys = changedKeys as? [String] ?? []
            Task { @MainActor in owner.systemChanged(keys: keys) }
        }, &context)
        if let store {
            let keys = ["Setup:/", "State:/Network/Global/IPv4", "State:/Network/Global/DNS"]
            let patterns = ["State:/Network/Interface/[^/]+/(IPv4|Link|AirPort)", "State:/Network/Service/[^/]+/(IPv4|DNS)"]
            if !SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray)
                || !SCDynamicStoreSetDispatchQueue(store, .main) {
                log("Startup", L("Could not monitor system network status."), error: true)
            }
        }
        observation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.woke() }
        }
        health()
        systemChanged()
        schedule("Startup")
    }

    private func startWiFiMonitoring() {
        guard !monitoring else { return }
        do { try wifi.startMonitoringEvent(with: .ssidDidChange)
            monitoring = true
            log("Wi-Fi", L("CoreWLAN SSID subscription registered.")) }
        catch { log("Wi-Fi", error.localizedDescription, error: true) }
    }

    func health() {
        let authorization = locator.authorizationStatus
        if locationAuth != authorization { locationAuth = authorization; changed() }
        login = SMAppService.mainApp.status
        center.getNotificationSettings { [weak self] settings in
            Task { @MainActor in self?.notificationAuth = settings.authorizationStatus }
        }
    }

    func locationAction() {
        if locationAuth == .notDetermined { locator.requestWhenInUseAuthorization() }
        else { settings("com.apple.preference.security?Privacy_LocationServices") }
    }
    func notificationAction() {
        guard !requestingNotifications else { return }
        requestingNotifications = true
        Task {
            defer { requestingNotifications = false }
            do {
                // Query again on click so we never act on a stale permission.
                notificationAuth = await center.notificationSettings().authorizationStatus
                switch notificationAuth {
                case .notDetermined:
                    NSApp.activate(ignoringOtherApps: true)
                    _ = try await center.requestAuthorization(options: [.alert, .sound])
                    notificationAuth = await center.notificationSettings().authorizationStatus
                case .denied:
                    settings("com.apple.Notifications-Settings.extension")
                case .authorized, .provisional, .ephemeral, nil:
                    break
                @unknown default: break
                }
            } catch {
                let message = F("Could not request notification permission: %@", error.localizedDescription)
                problem = message
                log("Settings", message, error: true)
            }
        }
    }
    func loginAction(_ enabled: Bool) {
        defer { health() }
        if login == .requiresApproval && enabled { SMAppService.openSystemSettingsLoginItems(); return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { problem = error.localizedDescription; log("Settings", error.localizedDescription, error: true) }
    }

    private func settings(_ path: String) {
        if let url = URL(string: "x-apple.systempreferences:\(path)") { NSWorkspace.shared.open(url) }
    }

    func replace(_ backup: Backup) {
        do {
            let data = try backup.encoded()
            let valid = try Backup.read(data)
            let needsEvaluation = self.backup.rules != valid.rules
                || self.backup.preferences.fallback != valid.preferences.fallback
                || self.backup.preferences.fallbackLocation != valid.preferences.fallbackLocation
                || self.backup.preferences.defaultLocation != valid.preferences.defaultLocation
                || self.backup.preferences.debounce != valid.preferences.debounce
            self.backup = valid
            UserDefaults.standard.set(try valid.encoded(), forKey: storageKey)
            changed()
            if needsEvaluation { schedule("Settings") }
        } catch { problem = L("Invalid backup or duplicate Wi-Fi name.") }
    }

    private func changed() { onUpdate?() }
    private func log(_ source: String, _ message: String, error: Bool = false) {
        entries.append(LogEntry(source: L(source), ssid: network.ssid, message: message, error: error))
        if entries.count > 100 { entries.removeFirst(entries.count - 100) }
    }
    func clearLog() { entries.removeAll() }
    func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entries.map(\.line).joined(separator: "\n"), forType: .string)
    }

    private func notify(_ title: String, _ body: String) {
        guard notificationAuth == .authorized || notificationAuth == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body
        if backup.preferences.sound { content.sound = .default }
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func alert(_ source: String, _ message: String) {
        log(source, message, error: true)
        let key = "\(network.ssid ?? ""):\(message)"
        if key != lastAlert {
            notify(L("Network operation failed"), network.ssid.map { F("“%@”: %@", $0, message) } ?? message)
            lastAlert = key
        }
    }

    private func refresh() async throws {
        nextSnapshot += 1
        let revision = nextSnapshot
        let (state, list) = try await work { (NetworkState.read(), try Commands.locations()) }
        guard revision > appliedSnapshot else { return }
        appliedSnapshot = revision
        if state.ssid != network.ssid {
            policy.observe(state.ssid)
            if state.ssid != nil { lastAlert = nil }
        }
        network = state
        locations = list
        changed()
    }

    private func systemChanged(keys: [String] = []) {
        guard !busy else { return }
        Task {
            do {
                let previousSSID = network.ssid
                try await refresh()
                guard !keys.isEmpty, let device = network.interface else { return }
                let prefix = "State:/Network/Interface/\(device)/"
                let wirelessEvent = keys.contains(prefix + "AirPort") || keys.contains(prefix + "Link")
                if previousSSID != network.ssid || (wirelessEvent && (!monitoring || network.ssid == nil)) {
                    schedule("Network event", preserveWake: true)
                }
            } catch { log("System", error.localizedDescription, error: true) }
        }
    }

    private func work<T>(_ block: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: block)) }
        }
    }

    func scan() async throws -> [String] {
        try await work {
            guard let wifi = CWWiFiClient.shared().interface() else { throw Failure(L("No Wi-Fi interface found.")) }
            return Array(Set(try wifi.scanForNetworks(withSSID: nil).compactMap { $0.ssid.map(trimmed) }
                .filter { !$0.isEmpty })).sorted()
        }
    }

    var menuStatus: (String, MenuResolution?)? {
        if recoveryBlocked { return (L("Review interrupted network changes"), .recovery) }
        if pause != .off { return (L("Automatic switching is paused."), nil) }
        switch policy.preview(ssid: network.ssid, paused: false, backup: backup, locations: locations) {
        case .manualHold: return (L("Keeping your manual choice until the Wi-Fi changes."), .apply)
        case .noWiFi:
            if waitingForWiFi && locationAuth == .authorizedAlways { return (L("Waiting for Wi-Fi to stabilize…"), .apply) }
            return (L("Wi-Fi name unavailable"), locationAuth == .authorizedAlways ? .apply : .location)
        case .decision(.missing(let name)):
            return (F("Location no longer available: %@", name), .rebind)
        default:
            return waitingForWiFi ? (L("Waiting for Wi-Fi to stabilize…"), .apply) : nil
        }
    }

    enum MenuResolution { case recovery, apply, location, rebind }

    func previewTarget(for ssid: String?) -> String? {
        switch Decision.evaluate(ssid: ssid, backup: backup, locations: locations) {
        case .hold: return nil
        case .missing(let name): return name
        case .already(let location), .switchTo(let location): return location.name
        }
    }

    func preview(for ssid: String?) -> String {
        switch policy.preview(ssid: ssid, paused: pause != .off, backup: backup, locations: locations) {
        case .noWiFi: return L("Wi-Fi name unavailable; kept the current location.")
        case .paused: return L("Automatic switching is paused.")
        case .manualHold: return L("Keeping your manual choice until the Wi-Fi changes.")
        case .decision(.hold): return L("No matching rule; kept the current location.")
        case .decision(.missing(let name)): return F("Location no longer available: %@", name)
        case .decision(.already(let location)): return F("Already using %@; no switch needed.", location.name)
        case .decision(.switchTo(let location)): return F("Would switch to %@.", location.name)
        }
    }

    private func cancelChecks() {
        fence.advance()
        evaluation?.cancel()
        wakeTimes.removeAll()
        pendingSource = nil
        waitingForWiFi = false
    }

    func setPause(_ mode: Pause) {
        pauseEnd?.cancel()
        cancelChecks()
        pause = mode
        changed()
        log("Manual", L(mode.rawValue))
        if mode == .timed {
            pauseEnd = Task { [weak self] in
                guard await Self.delay(1800) else { return }
                self?.setPause(.off)
            }
        } else if mode == .off { schedule("Manual", instant: true) }
    }

    func calibrate() {
        policy.calibrate()
        startWiFiMonitoring()
        health()
        changed()
        schedule("Calibration", instant: true)
    }

    private static func delay(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)); return !Task.isCancelled }
        catch { return false }
    }

    private func schedule(_ source: String, instant: Bool = false, preserveWake: Bool = false) {
        if !preserveWake { wakeTimes.removeAll() }
        let now = ProcessInfo.processInfo.systemUptime
        let first = now + (instant ? 0 : backup.preferences.debounce)
        plan(source, times: (0...3).map { first + Double($0) * 2 })
    }

    private func woke() {
        health()
        startWiFiMonitoring()
        cancelChecks()
        let now = ProcessInfo.processInfo.systemUptime
        wakeTimes = [2, 5, 10].map { now + $0 }
        plan("Wake", times: [])
    }

    /// One owner for debounce, retries and wake checks. A newer event invalidates the old plan.
    private func plan(_ source: String, times: [TimeInterval]) {
        let ticket = fence.advance()
        evaluation?.cancel()
        guard !busy else { pendingSource = source; return }
        wakeTimes.removeAll { $0 < ProcessInfo.processInfo.systemUptime }
        let checks = (times + wakeTimes).sorted()
        waitingForWiFi = pause == .off && !recoveryBlocked && (checks.first ?? 0) > ProcessInfo.processInfo.systemUptime
        evaluation = Task { [weak self] in
            defer {
                if let self, fence.isCurrent(ticket) { waitingForWiFi = false }
            }
            for time in checks {
                guard await Self.delay(time - ProcessInfo.processInfo.systemUptime),
                      let self, fence.isCurrent(ticket) else { return }
                let done = await evaluate(source, ticket: ticket)
                if done, fence.isCurrent(ticket) { wakeTimes.removeAll() }
                if done { return }
            }
        }
    }

    private func evaluate(_ source: String, ticket: Int) async -> Bool {
        guard !recoveryBlocked else { return true }
        guard !busy else { pendingSource = source; return true }
        do {
            try await refresh()
            guard fence.isCurrent(ticket), !Task.isCancelled else { return true }
            guard !busy else { pendingSource = source; return true }
            switch policy.preview(ssid: network.ssid, paused: pause != .off, backup: backup, locations: locations) {
            case .noWiFi:
                log(source, L("Wi-Fi name unavailable; kept the current location."))
                return pause != .off
            case .paused: break
            case .manualHold:
                log(source, L("Keeping your manual choice until the Wi-Fi changes."))
            case .decision(.hold), .decision(.already):
                lastAlert = nil
                log(source, preview(for: network.ssid))
            case .decision(.missing):
                alert(source, preview(for: network.ssid))
            case .decision(.switchTo(let location)):
                let ssid = network.ssid
                busy = true
                defer { finishWork() }
                let fence = fence
                let outcome = try await work {
                    try Commands.switchTo(location.id, ifStill: {
                        NetworkState.currentSSID() == ssid && fence.isCurrent(ticket)
                    })
                }
                try await refresh()
                if pendingSource == nil, pause == .off,
                   (outcome == .stale && fence.isCurrent(ticket)) || (network.ssid != nil && network.ssid != ssid) {
                    pendingSource = "Wi-Fi"
                }
                if outcome == .switched { switched(location, source: source, ssid: ssid) }
            }
            return true
        } catch {
            alert(source, error.localizedDescription)
            return true
        }
    }

    private func switched(_ location: Location, source: String, ssid: String?) {
        lastAlert = nil
        let message = F("“%@” → %@", ssid ?? "—", location.name)
        log(source, message)
        if backup.preferences.notifications { notify(L("Network location switched"), message) }
    }

    func manual(_ location: Location) {
        guard !recoveryBlocked else { reviewRecovery(); return }
        guard !busy else { return }
        cancelChecks()
        busy = true
        Task {
            defer { finishWork() }
            do {
                let (ssid, outcome) = try await work {
                    let ssid = NetworkState.currentSSID()
                    let outcome = try Commands.switchTo(location.id)
                    return (ssid, outcome)
                }
                policy.hold(on: ssid)
                try await refresh()
                policy.observe(network.ssid)
                if pendingSource == nil, network.ssid != nil, network.ssid != ssid { pendingSource = "Wi-Fi" }
                changed()
                if outcome == .switched { switched(location, source: "Manual", ssid: ssid) }
                else if ssid != nil { log("Manual", L("Keeping your manual choice until the Wi-Fi changes.")) }
            } catch { alert("Manual", error.localizedDescription); problem = error.localizedDescription; try? await refresh() }
        }
    }

    private func finishWork() {
        busy = false
        if let source = pendingSource {
            pendingSource = nil
            schedule(source, preserveWake: true)
        }
    }

    enum Change { case create(String), delete(Location), edit(Location, NetworkDraft) }

    func submit(_ change: Change) {
        guard !recoveryBlocked else { reviewRecovery(); return }
        guard !busy else { return }
        cancelChecks()
        busy = true
        let device = network.interface
        Task {
            defer { configRevision += 1; finishWork() }
            do {
                try await work {
                    let list = try Commands.locations()
                    guard let original = list.first(where: \.current) else { return }
                    switch change {
                    case .create(let name):
                        guard !list.contains(where: { $0.name == name }) else { throw Failure(L("That location name already exists.")) }
                        try Commands.administer([Commands.line(Commands.setup, ["-createlocation", name, "populate"])], original: original)
                        guard try Commands.locations().contains(where: { $0.name == name }) else {
                            throw Failure(L("macOS did not create the location."))
                        }
                    case .delete(let location):
                        guard let target = list.first(where: { $0.id == location.id }),
                              !target.isDefault, !target.current, list.count > 1,
                              list.filter({ $0.name == target.name }).count == 1 else {
                            throw Failure(L("This location cannot be deleted."))
                        }
                        try Commands.administer([Commands.line(Commands.setup, ["-deletelocation", target.name])], original: original)
                        guard try !Commands.locations().contains(where: { $0.id == target.id }) else {
                            throw Failure(L("macOS did not delete the location."))
                        }
                    case .edit(let location, let draft):
                        guard let target = list.first(where: { $0.id == location.id }),
                              let latest = NetworkDraft.read(target, device: device),
                              latest.sameSnapshot(as: draft), latest.editable, draft.validation.valid,
                              let device else {
                            throw Failure(L("Wi-Fi service or configuration changed. Reload and try again."))
                        }
                        let journal = RecoveryJournal(baseline: latest, draft: draft, original: original, target: target, device: device)
                        try journal.save()
                        do {
                            try Commands.applyNetwork(draft, replacing: latest, target: target, original: original)
                            try FileManager.default.removeItem(at: RecoveryJournal.file)
                        } catch {
                            if (try? journal.check().unchanged) == true {
                                try? FileManager.default.removeItem(at: RecoveryJournal.file)
                            }
                            throw error
                        }
                    }
                }
                lastAlert = nil
                log("Settings", L("Network settings saved."))
            } catch {
                if !error.localizedDescription.contains("(-128)") {
                    problem = error.localizedDescription
                    alert("Settings", error.localizedDescription)
                }
            }
            inspectRecovery()
            try? await refresh()
        }
    }

    private func inspectRecovery() {
        do {
            if let journal = try RecoveryJournal.load() {
                recoveryBlocked = true
                recovery = try journal.check()
            } else {
                recoveryBlocked = false
                recovery = nil
            }
        } catch {
            recoveryBlocked = true
            recovery = nil
            log("Settings", F("Could not read recovery record: %@", error.localizedDescription), error: true)
        }
        changed()
    }

    func reviewRecovery() { inspectRecovery(); showRecovery = recoveryBlocked }

    func resolveRecovery(restore: Bool) {
        guard !busy, recoveryBlocked else { return }
        cancelChecks()
        busy = true
        Task {
            defer { configRevision += 1; finishWork() }
            do {
                try await work {
                    if restore {
                        guard let journal = try RecoveryJournal.load() else {
                            throw Failure(L("The saved settings cannot be restored safely."))
                        }
                        try journal.restore()
                    }
                    try FileManager.default.removeItem(at: RecoveryJournal.file)
                }
                showRecovery = false
            } catch { problem = error.localizedDescription; log("Settings", error.localizedDescription, error: true) }
            inspectRecovery()
            try? await refresh()
        }
    }
}

extension Controller: CLLocationManagerDelegate, CWEventDelegate, UNUserNotificationCenterDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            health()
            startWiFiMonitoring()
            schedule("Location permission")
        }
    }
    nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor in
            guard network.interface == nil || network.interface == interfaceName else { return }
            schedule("Wi-Fi", preserveWake: true)
        }
    }
    nonisolated func clientConnectionInvalidated() {
        Task { @MainActor in
            monitoring = false
            log("Wi-Fi", L("Wi-Fi event connection invalidated."), error: true)
        }
    }
    nonisolated func clientConnectionInterrupted() {
        Task { @MainActor in log("Wi-Fi", L("Wi-Fi event connection interrupted."), error: true) }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
