import Foundation
import Darwin
import NetSwitchCore

struct RecoveryJournal: Codable {
    struct Values: Codable, Equatable {
        var manual: Bool
        var ip, mask, router, dns: String
        var clientID: String?

        init(_ draft: NetworkDraft) {
            manual = draft.manual
            ip = manual ? trimmed(draft.ip) : ""
            mask = manual ? trimmed(draft.mask) : ""
            router = manual ? trimmed(draft.router) : ""
            dns = (Address.dns(draft.dns) ?? []).joined(separator: "\n")
            clientID = manual ? nil : draft.clientID
        }

        func copy(into draft: NetworkDraft) -> NetworkDraft {
            var draft = draft
            draft.manual = manual
            draft.ip = ip
            draft.mask = mask
            draft.router = router
            draft.dns = dns
            draft.clientID = clientID
            return draft
        }

        func sameIPv4(as other: Self) -> Bool {
            manual == other.manual && ip == other.ip && mask == other.mask
                && router == other.router && clientID == other.clientID
        }

        var summary: String {
            let method = manual ? "\(ip) / \(mask) · \(L("Router")): \(router)" : "DHCP"
            return "\(method) · DNS: \(dns.isEmpty ? L("Automatic DNS") : dns.replacingOccurrences(of: "\n", with: ", "))"
        }
    }

    let previous, requested: Values
    let original, target: LocationReference
    let device, serviceID: String
    let date: Date

    init(baseline: NetworkDraft, draft: NetworkDraft, original: Location, target: Location, device: String) {
        self.previous = Values(baseline)
        self.requested = Values(draft)
        self.original = LocationReference(original)
        self.target = LocationReference(target)
        self.device = device
        self.serviceID = baseline.serviceID
        self.date = Date()
    }

    func check() throws -> Review {
        let locations = try Commands.locations()
        let current = locations.first(where: \.current)
        let target = locations.first { $0.id == self.target.id }
        let draft = target.flatMap { NetworkDraft.read($0, device: device) }
        let values = draft.map(Values.init)
        let canRestore = (draft?.editable == true && draft?.serviceID == serviceID)
            && values.map(allows) == true
            && locations.contains { $0.id == original.id }
            && (current?.id == original.id || current?.id == self.target.id)
        return Review(journal: self, current: current?.name, values: values,
                      unchanged: canRestore && current?.id == original.id && values == previous,
                      canRestore: canRestore)
    }

    func restore(using apply: (NetworkDraft, NetworkDraft, Location, Location) throws -> Void = {
        try Commands.applyNetwork($0, replacing: $1, target: $2, original: $3)
    }) throws {
        guard try check().canRestore else { throw Failure(L("The saved settings cannot be restored safely.")) }
        let list = try Commands.locations()
        guard let active = list.first(where: \.current),
              active.id == original.id || active.id == target.id,
              let original = list.first(where: { $0.id == self.original.id }),
              let target = list.first(where: { $0.id == self.target.id }),
              let draft = NetworkDraft.read(target, device: device),
              draft.editable, draft.serviceID == serviceID else {
            throw Failure(L("The saved settings cannot be restored safely."))
        }
        let now = Values(draft)
        guard allows(now) else { throw Failure(L("The saved settings cannot be restored safely.")) }
        if now != previous { try apply(previous.copy(into: draft), draft, target, active) }
        if active.id != original.id {
            _ = try Commands.switchTo(original.id, ifStill: {
                (try? Commands.locations().first(where: \.current)?.id) == active.id
            })
        }
        guard try check().unchanged else { throw Failure(L("The saved settings cannot be restored safely.")) }
    }

    private func allows(_ value: Values) -> Bool {
        (value.sameIPv4(as: previous) || value.sameIPv4(as: requested))
            && (value.dns == previous.dns || value.dns == requested.dns)
    }

    struct Review {
        let journal: RecoveryJournal
        let current: String?
        let values: Values?
        let unchanged, canRestore: Bool
    }

    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NetSwitch", isDirectory: true).appendingPathComponent("network-recovery.json")

    static func load(at file: URL = file) throws -> Self? {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return nil
        }
    }

    func save(at file: URL = Self.file) throws {
        // Write privately before replacing the journal, then sync the file and parent
        // directory before allowing the first network mutation.
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".recovery-\(UUID())")
        let data = try JSONEncoder().encode(self)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor); try? FileManager.default.removeItem(at: temporary) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard rename(temporary.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let directory = open(file.deletingLastPathComponent().path, O_RDONLY)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        guard fsync(directory) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
