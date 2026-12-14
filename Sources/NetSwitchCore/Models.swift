import Foundation
import Darwin

public struct Location: Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let current: Bool
    public var isDefault: Bool { ["automatic", "自动"].contains(name.lowercased()) }
    public static func parse(_ output: String) -> [Self] {
        let regex = try! NSRegularExpression(pattern: #"^\s*(\*)?\s*([\da-fA-F-]{36})\s+\((.*)\)\s*$"#)
        return output.split(separator: "\n").compactMap { line in
            let line = String(line)
            guard let m = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let idRange = Range(m.range(at: 2), in: line),
                  let nameRange = Range(m.range(at: 3), in: line),
                  let id = UUID(uuidString: String(line[idRange])) else { return nil }
            return Self(id: id, name: String(line[nameRange]), current: m.range(at: 1).location != NSNotFound)
        }
    }
}

public func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

public struct Rule: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var ssid: String
    public var enabled = true
    public var locationID: UUID
    public var locationName: String
    private enum CodingKeys: String, CodingKey { case id, ssid, enabled, locationID, locationName }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        ssid = try values.decode(String.self, forKey: .ssid)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        locationID = try values.decode(UUID.self, forKey: .locationID)
        locationName = try values.decode(String.self, forKey: .locationName)
    }
    public init(ssid: String, locationID: UUID, locationName: String) {
        self.ssid = trimmed(ssid)
        self.locationID = locationID
        self.locationName = locationName
    }
}

public struct LocationReference: Codable, Equatable {
    public let id: UUID
    public let name: String
    public init(_ location: Location) { id = location.id; name = location.name }
}

public struct Preferences: Codable, Equatable {
    public var fallback = false
    public var defaultLocation: LocationReference?
    public var fallbackLocation: LocationReference?
    public var debounce = 1.5
    public var showMenu = true
    public var showMenuLocation = true
    public var showMenuSpeed = true
    public var menuVisible: Bool { showMenu || showMenuLocation || showMenuSpeed }
    public var showDock = true
    public var notifications = false
    public var sound = false
    private enum CodingKeys: String, CodingKey { case fallback, defaultLocation, fallbackLocation, debounce, showMenu, showMenuLocation, showMenuSpeed, showDock, notifications, sound }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fallback = try values.decode(Bool.self, forKey: .fallback)
        defaultLocation = try values.decodeIfPresent(LocationReference.self, forKey: .defaultLocation)
        fallbackLocation = try values.decodeIfPresent(LocationReference.self, forKey: .fallbackLocation)
        debounce = try values.decode(Double.self, forKey: .debounce)
        showMenu = try values.decode(Bool.self, forKey: .showMenu)
        showMenuLocation = try values.decodeIfPresent(Bool.self, forKey: .showMenuLocation) ?? showMenu
        showMenuSpeed = try values.decodeIfPresent(Bool.self, forKey: .showMenuSpeed) ?? showMenu
        showDock = try values.decodeIfPresent(Bool.self, forKey: .showDock) ?? true
        notifications = try values.decode(Bool.self, forKey: .notifications)
        sound = try values.decode(Bool.self, forKey: .sound)
    }
    public init() {}
}

public struct Backup: Codable, Equatable {
    public var version = 1
    public var rules: [Rule] = []
    public var preferences = Preferences()
    public init() {}
    public enum Invalid: Error { case backup }
    public static func read(_ data: Data) throws -> Self {
        var backup = try JSONDecoder().decode(Self.self, from: data)
        for index in backup.rules.indices { backup.rules[index].ssid = trimmed(backup.rules[index].ssid) }
        guard backup.version == 1, (0...30).contains(backup.preferences.debounce),
              backup.rules.allSatisfy({ !$0.ssid.isEmpty && !trimmed($0.locationName).isEmpty }),
              Set(backup.rules.map(\.id)).count == backup.rules.count,
              Set(backup.rules.map(\.ssid)).count == backup.rules.count else { throw Invalid.backup }
        return backup
    }
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

public enum Decision: Equatable {
    case hold, missing(String), already(Location), switchTo(Location)
    public static func evaluate(ssid: String?, backup: Backup, locations: [Location]) -> Self {
        guard let ssid = ssid.map(trimmed), !ssid.isEmpty else { return .hold }
        let target: Location?
        if let rule = backup.rules.first(where: { $0.enabled && $0.ssid == ssid }) {
            guard let location = locations.first(where: { $0.id == rule.locationID }) else {
                return .missing(rule.locationName)
            }
            target = location
        } else {
            guard backup.preferences.fallback else { return .hold }
            if let reference = backup.preferences.fallbackLocation ?? backup.preferences.defaultLocation {
                guard let location = locations.first(where: { $0.id == reference.id }) else {
                    return .missing(reference.name)
                }
                target = location
            } else {
                guard let automatic = locations.first(where: \.isDefault) else { return .missing("Automatic / 自动") }
                target = automatic
            }
        }
        guard let target else { return .hold }
        return target.current ? .already(target) : .switchTo(target)
    }
}

public enum Address {
    public static func ipv4(_ text: String) -> Bool {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        return fields.count == 4 && fields.allSatisfy { field in
            !field.isEmpty && (field.count == 1 || field.first != "0")
                && field.utf8.allSatisfy { (48...57).contains($0) } && UInt8(field) != nil
        }
    }
    public static func mask(_ text: String) -> Bool {
        guard ipv4(text) else { return false }
        var value = in_addr()
        _ = inet_pton(AF_INET, text, &value)
        let zeros = ~UInt32(bigEndian: value.s_addr)
        return zeros & (zeros &+ 1) == 0
    }
    public static func dns(_ text: String) -> [String]? {
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ",，\n\r")).map(trimmed).filter { !$0.isEmpty }
        return parts.allSatisfy { item in
            var value = in6_addr()
            return !item.contains("\0") && (ipv4(item) || inet_pton(AF_INET6, item, &value) == 1)
        } ? parts : nil
    }
}
