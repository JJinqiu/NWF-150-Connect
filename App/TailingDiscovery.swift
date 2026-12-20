import Foundation
#if canImport(Darwin)
import Darwin
#endif

enum TailingDiscovery {
    private static func number(_ address: String) -> UInt32? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let byte = UInt8(part) else { return nil }
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private static func text(_ value: UInt32) -> String {
        "\(value >> 24).\((value >> 16) & 255).\((value >> 8) & 255).\(value & 255)"
    }

    #if canImport(Darwin)
    private static func netmask(localIP: String) -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  let mask = entry.pointee.ifa_netmask,
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            guard text(ip) == localIP else { continue }
            return mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                text(UInt32(bigEndian: $0.pointee.sin_addr.s_addr))
            }
        }
        return nil
    }

    static func isOnSameSubnet(localIP: String, peerIP: String) -> Bool {
        guard let maskText = netmask(localIP: localIP), let mask = number(maskText), mask > 0,
              let local = number(localIP), let peer = number(peerIP) else { return false }
        return local & mask == peer & mask
    }

    #endif
}
