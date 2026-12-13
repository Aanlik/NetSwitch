import Foundation
import CoreWLAN
import SystemConfiguration
import NetSwitchCore

struct NetworkState {
    var ssid: String?
    var interface: String?
    var ipv4Method: String?
    var ip = ""
    var mask = ""
    var router = ""
    var dns = [String]()

    static func currentSSID(_ interface: CWInterface? = CWWiFiClient.shared().interface()) -> String? {
        guard let ssid = interface?.ssid().map(trimmed), !ssid.isEmpty else { return nil }
        return ssid
    }

    static func read() -> Self {
        let wifi = CWWiFiClient.shared().interface()
        var state = Self(ssid: currentSSID(wifi), interface: wifi?.interfaceName)
        guard let device = state.interface,
              let store = SCDynamicStoreCreate(nil, "NetSwitch snapshot" as CFString, nil, nil) else { return state }
        func info(_ key: String) -> [String: Any] {
            SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] ?? [:]
        }
        let ipv4 = info("State:/Network/Interface/\(device)/IPv4")
        state.ip = (ipv4["Addresses"] as? [String])?.first ?? ""
        state.mask = (ipv4["SubnetMasks"] as? [String])?.first ?? ""
        if let prefs = SCPreferencesCreate(nil, "NetSwitch snapshot" as CFString, nil),
           let set = SCNetworkSetCopyCurrent(prefs),
           let service = wifiService(set, device: device),
           let serviceID = SCNetworkServiceGetServiceID(service) {
            let base = "State:/Network/Service/\(serviceID as String)"
            state.router = info("\(base)/IPv4")["Router"] as? String ?? ""
            if SCNetworkServiceGetEnabled(service),
               let protocolIPv4 = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeIPv4),
               SCNetworkProtocolGetEnabled(protocolIPv4) {
                let configuration = SCNetworkProtocolGetConfiguration(protocolIPv4) as? [String: Any]
                state.ipv4Method = configuration?["ConfigMethod"] as? String
            } else {
                state.ipv4Method = "Disabled"
            }
            let configuredDNS = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS)
                .flatMap { SCNetworkProtocolGetConfiguration($0) as? [String: Any] }
            state.dns = info("\(base)/DNS")["ServerAddresses"] as? [String]
                ?? configuredDNS?["ServerAddresses"] as? [String] ?? []
        }
        return state
    }

    static func wifiService(_ set: SCNetworkSet, device: String) -> SCNetworkService? {
        let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] ?? []
        let matches = services.filter { service in
            guard let interface = SCNetworkServiceGetInterface(service) else { return false }
            return SCNetworkInterfaceGetBSDName(interface) as String? == device
        }
        return matches.count == 1 ? matches.first : nil
    }
}

struct NetworkDraft {
    var manual = false
    var ip = ""
    var mask = "255.255.255.0"
    var router = ""
    var dns = ""
    var service = ""
    var editable = true
    var serviceID = ""
    var clientID: String?
    var originalIPv4: [String: Any] = [:]
    var originalDNS: [String: Any] = [:]

    static func read(_ location: Location, device: String?) -> Self? {
        guard let device, let prefs = SCPreferencesCreate(nil, "NetSwitch editor" as CFString, nil),
              let sets = SCNetworkSetCopyAll(prefs) as? [SCNetworkSet],
              let set = sets.first(where: { (SCNetworkSetGetSetID($0) as String?).flatMap(UUID.init(uuidString:)) == location.id }),
              let service = NetworkState.wifiService(set, device: device),
              let name = SCNetworkServiceGetName(service), let id = SCNetworkServiceGetServiceID(service) else { return nil }
        let ipv4 = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeIPv4)
            .flatMap { SCNetworkProtocolGetConfiguration($0) as? [String: Any] } ?? [:]
        let dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS)
            .flatMap { SCNetworkProtocolGetConfiguration($0) as? [String: Any] } ?? [:]
        let method = ipv4["ConfigMethod"] as? String
        return Self(manual: method == "Manual",
                    ip: (ipv4["Addresses"] as? [String])?.first ?? "",
                    mask: (ipv4["SubnetMasks"] as? [String])?.first ?? "255.255.255.0",
                    router: ipv4["Router"] as? String ?? "",
                    dns: (dns["ServerAddresses"] as? [String] ?? []).joined(separator: "\n"),
                    service: name as String,
                    editable: (method == "DHCP" || method == "Manual")
                        && Set(ipv4.keys).isSubset(of: method == "Manual"
                            ? ["ConfigMethod", "Addresses", "SubnetMasks", "Router"]
                            : ["ConfigMethod", "DHCPClientID"])
                        && (ipv4["Addresses"] as? [String] ?? []).count <= 1
                        && (ipv4["SubnetMasks"] as? [String] ?? []).count <= 1,
                    serviceID: id as String, clientID: ipv4["DHCPClientID"] as? String,
                    originalIPv4: ipv4, originalDNS: dns)
    }

    var validation: NetworkValidation {
        NetworkValidation(manual: manual, ip: ip, mask: mask, router: router, dns: dns)
    }

    var commands: [String]? {
        guard !service.isEmpty, let servers = Address.dns(dns) else { return nil }
        let ip = trimmed(ip), mask = trimmed(mask), router = trimmed(router)
        guard !manual || (Address.ipv4(ip) && Address.mask(mask) && Address.ipv4(router)) else { return nil }
        return [
            Commands.line(Commands.setup, manual ? ["-setmanual", service, ip, mask, router] : ["-setdhcp", service, clientID ?? "Empty"]),
            Commands.line(Commands.setup, ["-setdnsservers", service] + (servers.isEmpty ? ["Empty"] : servers))
        ]
    }

    func sameSnapshot(as other: Self) -> Bool {
        serviceID == other.serviceID
            && (originalIPv4 as NSDictionary).isEqual(to: other.originalIPv4)
            && (originalDNS as NSDictionary).isEqual(to: other.originalDNS)
    }

    private static let preferencesFile = "/Library/Preferences/SystemConfiguration/preferences.plist"

    func shellSnapshotGuard() -> String? {
        guard UUID(uuidString: serviceID) != nil else { return nil }
        return ["IPv4", "DNS"].map { protocolName in
            let args = ["-extract", "NetworkServices.\(serviceID).\(protocolName)", "xml1", "-o", "-", Self.preferencesFile]
            // DNS can be absent. Treat missing as an explicit snapshot value.
            let old = try? Commands.run("/usr/bin/plutil", args)
            let read = Commands.line("/usr/bin/plutil", args)
            if let old { return "[ \"$(\(read) 2>/dev/null)\" = \(Commands.quote(old)) ]" }
            return "! \(read) >/dev/null 2>&1"
        }.joined(separator: " && ")
    }

    func shellServiceGuard(in target: Location) -> String {
        let name = Self.extract("NetworkServices.\(serviceID).UserDefinedName")
        let link = Self.extract("Sets.\(target.id.uuidString).Network.Service.\(serviceID).__LINK__")
        return "[ \"$(\(name) 2>/dev/null)\" = \(Commands.quote(service)) ] && "
            + "[ \"$(\(link) 2>/dev/null)\" = \(Commands.quote("/NetworkServices/\(serviceID)")) ]"
    }

    // plutil reads the committed configuration, not DHCP leases or global/VPN DNS.
    private static func extract(_ path: String) -> String {
        Commands.line("/usr/bin/plutil", ["-extract", path, "raw", "-o", "-", preferencesFile])
    }

    // plutil reads the committed configuration, not DHCP leases or global/VPN DNS.
    func shellChecks() -> [String]? {
        guard UUID(uuidString: serviceID) != nil, let dns = Address.dns(dns) else { return nil }
        func extract(_ path: String) -> String { Self.extract("NetworkServices.\(serviceID).\(path)") }
        func equals(_ path: String, _ value: String) -> String {
            "[ \"$(\(extract(path)) 2>/dev/null)\" = \(Commands.quote(value)) ]"
        }
        var v4 = [equals("IPv4.ConfigMethod", manual ? "Manual" : "DHCP")]
        if manual {
            v4 += [equals("IPv4.Addresses.0", trimmed(ip)), equals("IPv4.SubnetMasks.0", trimmed(mask)),
                   equals("IPv4.Router", trimmed(router))]
        } else {
            v4 += [equals("IPv4.DHCPClientID", clientID ?? "")]
        }
        let dnsChecks: [String]
        if dns.isEmpty {
            let raw = extract("DNS.ServerAddresses")
            dnsChecks = ["{ count=$(\(raw) 2>/dev/null || :); [ -z \"$count\" ] || [ \"$count\" = 0 ]; }"]
        } else {
            dnsChecks = [equals("DNS.ServerAddresses", String(dns.count))] + dns.enumerated().map {
                equals("DNS.ServerAddresses.\($0.offset)", $0.element)
            }
        }
        return [v4.joined(separator: " && "), dnsChecks.joined(separator: " && ")]
    }

}
