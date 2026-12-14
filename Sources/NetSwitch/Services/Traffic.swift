import Foundation
import Darwin

struct Traffic {
    struct Bytes {
        let sent: UInt64
        let received: UInt64
    }
    let time: TimeInterval
    let interfaces: [UInt16: Bytes]

    func rates(since previous: Traffic?) -> [String] {
        guard let previous, time > previous.time, time - previous.time < 5 else { return ["—", "—"] }
        func rate(_ key: KeyPath<Bytes, UInt64>) -> String {
            var bytes = 0.0
            for (id, counters) in interfaces {
                guard let old = previous.interfaces[id], counters[keyPath: key] >= old[keyPath: key] else { continue }
                bytes += Double(counters[keyPath: key] - old[keyPath: key])
            }
            let speed = bytes / (time - previous.time)
            for (scale, unit) in [(1e9, "GB/s"), (1e6, "MB/s"), (1e3, "KB/s"), (1, "B/s")] where speed >= scale || scale == 1 {
                let value = speed / scale
                return String(format: value < 10 && scale > 1 ? "%.1f " : "%.0f ", value) + unit
            }
            return "—"
        }
        return [rate(\.sent), rate(\.received)]
    }

    // 64-bit counters avoid wrapping on fast links. Count en* once, not VPN/bridge copies.
    static func sample() -> Traffic? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ sysctl(&mib, 6, $0.baseAddress, &size, nil, 0) }) == 0 else { return nil }
        var result: [UInt16: Bytes] = [:]
        var offset = 0
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        while offset + 4 <= size {
            let length = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
            guard length >= 4, offset + length <= size else { return nil }
            defer { offset += length }
            guard data[offset + 3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size else { continue }
            let info = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self) }
            guard if_indextoname(UInt32(info.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") else { continue }
            result[info.ifm_index] = Bytes(sent: info.ifm_data.ifi_obytes, received: info.ifm_data.ifi_ibytes)
        }
        return Traffic(time: ProcessInfo.processInfo.systemUptime, interfaces: result)
    }
}
