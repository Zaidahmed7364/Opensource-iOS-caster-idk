import Darwin

enum NetworkAddresses {
    /// IPv4 addresses that a computer nearby could reach: Wi-Fi, Ethernet and
    /// Personal Hotspot. Cellular and VPN interfaces cannot broadcast, so
    /// checking that flag leaves them out without relying on interface names.
    static func current() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }

        let wanted = IFF_UP | IFF_RUNNING | IFF_BROADCAST
        var found: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard Int32(bitPattern: interface.ifa_flags) & wanted == wanted,
                  let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address, socklen_t(address.pointee.sa_len),
                &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let text = String(cString: host)
            if !found.contains(text) { found.append(text) }
        }
        // 169.254.x.x means no router gave out an address. It rarely works.
        let selfAssigned = found.filter { $0.hasPrefix("169.254.") }
        return found.filter { !$0.hasPrefix("169.254.") } + selfAssigned
    }
}
