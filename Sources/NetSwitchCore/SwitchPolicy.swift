import Foundation

/// A manual choice belongs to the last identifiable Wi-Fi, not to a timer or
/// an individual callback. An empty SSID during reconnect does not end it.
public struct SwitchPolicy {
    public enum Preview: Equatable {
        case noWiFi, paused, manualHold, decision(Decision)
    }

    public private(set) var manualSSID: String?
    public init() {}

    public mutating func hold(on ssid: String?) { manualSSID = Self.normalized(ssid) }
    public mutating func calibrate() { manualSSID = nil }
    public mutating func observe(_ ssid: String?) {
        if let ssid = Self.normalized(ssid), ssid != manualSSID { manualSSID = nil }
    }

    public func preview(ssid: String?, paused: Bool, backup: Backup, locations: [Location]) -> Preview {
        guard let ssid = Self.normalized(ssid) else { return .noWiFi }
        if paused { return .paused }
        if ssid == manualSSID { return .manualHold }
        return .decision(Decision.evaluate(ssid: ssid, backup: backup, locations: locations))
    }

    private static func normalized(_ ssid: String?) -> String? {
        guard let value = ssid.map(trimmed), !value.isEmpty else { return nil }
        return value
    }
}

/// A queued system command can consult this fence immediately before it commits,
/// even when a newer callback or the pause control runs on the main actor.
public final class EvaluationFence: @unchecked Sendable {
    private let lock = NSLock()
    private var revision = 0
    public init() {}

    @discardableResult public func advance() -> Int {
        lock.lock()
        defer { lock.unlock() }
        revision += 1
        return revision
    }

    public func isCurrent(_ ticket: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return revision == ticket
    }
}
