import Foundation

public enum NetworkInputIssue: String, Equatable {
    case invalidIP = "Enter a valid IPv4 address."
    case invalidMask = "Enter a contiguous subnet mask, such as 255.255.255.0."
    case invalidRouter = "Enter a valid IPv4 gateway."
    case invalidDNS = "Use only IPv4 or IPv6 addresses for DNS."
    case reservedHost = "This address is the subnet address or broadcast address."
    case reservedRouter = "The gateway is the subnet address or broadcast address."
    case sameHost = "The gateway cannot be the same as this Mac’s IP address."
    case outsideSubnet = "The gateway is outside this subnet. Verify that this is intentional."
}

public struct NetworkValidation {
    public var ip: NetworkInputIssue?
    public var mask: NetworkInputIssue?
    public var router: NetworkInputIssue?
    public var dns: NetworkInputIssue?
    public var warning: NetworkInputIssue?
    public var valid: Bool { ip == nil && mask == nil && router == nil && dns == nil }

    public init(manual: Bool, ip: String, mask: String, router: String, dns: String) {
        self.dns = Address.dns(dns) == nil ? .invalidDNS : nil
        guard manual else { return }
        let ip = trimmed(ip), mask = trimmed(mask), router = trimmed(router)
        let host = Self.number(ip), gateway = Self.number(router)
        self.ip = host == nil ? .invalidIP : nil
        self.router = gateway == nil ? .invalidRouter : nil
        self.mask = Address.mask(mask) ? nil : .invalidMask
        guard self.mask == nil, let bits = Self.number(mask), let host else { return }
        let network = host & bits, broadcast = network | ~bits
        // /31 and /32 do not have the ordinary network/broadcast host exclusion.
        if ~bits > 1, host == network || host == broadcast { self.ip = .reservedHost }
        if let gateway {
            if gateway == host { self.router = .sameHost }
            else if ~bits > 1, gateway == network || gateway == broadcast { self.router = .reservedRouter }
            else if gateway & bits != network { warning = .outsideSubnet }
        }
    }

    private static func number(_ value: String) -> UInt32? {
        guard Address.ipv4(value) else { return nil }
        return value.split(separator: ".").reduce(0) { ($0 << 8) | (UInt32($1) ?? 0) }
    }
}
