import Foundation

enum MAC {
    /// "94:83:c4:1:2:3" -> "94:83:c4:01:02:03". Returns nil for anything that is not 6 hex octets.
    static func normalize(_ raw: String) -> String? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var out: [String] = []
        for p in parts {
            guard (1...2).contains(p.count), p.allSatisfy(\.isHexDigit) else { return nil }
            out.append(p.count == 1 ? "0" + p.lowercased() : p.lowercased())
        }
        return out.joined(separator: ":")
    }

    /// Placeholder macOS reports when it hides the real address from unprivileged apps.
    static func isMasked(_ mac: String) -> Bool { mac == "02:00:00:00:00:00" }

    /// Group bit set: broadcast (ff:..), IPv4 multicast (01:00:5e:..) and IPv6 multicast (33:33:..).
    static func isMulticast(_ mac: String) -> Bool {
        UInt8(mac.prefix(2), radix: 16).map { $0 & 1 == 1 } ?? false
    }
}

/// Stable device identity: real MAC when macOS exposes it, else the router/Bonjour name, else the IP.
enum DeviceKey {
    static func make(mac: String?, name: String?, ip: String) -> String {
        if let mac { return mac }
        if let name = name.nonEmpty { return "name:" + name.lowercased() }
        return "ip:" + ip
    }
}

enum IPv4 {
    static func parse(_ s: String) -> UInt32? {
        var a = in_addr()
        guard inet_pton(AF_INET, s, &a) == 1 else { return nil }
        return UInt32(bigEndian: a.s_addr)
    }

    static func string(_ v: UInt32) -> String {
        "\(v >> 24).\((v >> 16) & 255).\((v >> 8) & 255).\(v & 255)"
    }

    static func isMulticast(_ v: UInt32) -> Bool { v >> 28 == 0xE }

    /// RFC 1918 + link-local. Anything sent outside the VPN must target one of these, so the real public IP never leaks.
    static func isPrivate(_ s: String?) -> Bool {
        guard let s, let v = parse(s) else { return false }
        return v >> 24 == 10 || v >> 20 == 0xAC1 || v >> 16 == 0xC0A8 || v >> 16 == 0xA9FE
    }
}

struct ARPEntry: Equatable {
    var ip: String
    var mac: String
    var interface: String
}

enum ARP {
    /// Parses `arp -an`: `? (192.168.8.1) at 94:83:c4:1:2:3 on en0 ifscope [ethernet]`.
    static func parse(_ output: String) -> [ARPEntry] {
        var seen = Set<String>()
        var result: [ARPEntry] = []
        for line in output.split(separator: "\n") {
            guard let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"), open < close else { continue }
            let ip = String(line[line.index(after: open)..<close])
            let rest = line[line.index(after: close)...].split(separator: " ")
            guard rest.count >= 4, rest[0] == "at", rest[2] == "on",
                  let mac = MAC.normalize(String(rest[1])), // "(incomplete)" fails here
                  let addr = IPv4.parse(ip),
                  !IPv4.isMulticast(addr), !MAC.isMulticast(mac), mac != "ff:ff:ff:ff:ff:ff",
                  seen.insert(ip).inserted
            else { continue }
            result.append(ARPEntry(ip: ip, mac: mac, interface: String(rest[3])))
        }
        return result
    }
}

enum RouteInfo {
    /// Parses `route -n get default` for `gateway:` and `interface:`.
    static func parse(_ output: String) -> (gateway: String?, interface: String?) {
        var gateway: String?, interface: String?
        for line in output.split(separator: "\n") {
            let kv = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            if kv[0] == "gateway" { gateway = kv[1] } else if kv[0] == "interface" { interface = kv[1] }
        }
        return (gateway, interface)
    }
}

struct NetworkInfo: Equatable {
    var interface: String
    var ip: String
    var netmask: String
    var gateway: String?
    var mac: String?

    /// The range we actually sweep. shortcut: anything larger than a /24 is cut down to the /24 around our IP;
    /// a real sweep of a /16 would be 65k probes. Upgrade if big-subnet support is ever needed.
    var sweep: (base: UInt32, prefix: Int)? {
        guard let ip = IPv4.parse(ip), let mask = IPv4.parse(netmask) else { return nil }
        return Self.sweepRange(ip: ip, mask: mask)
    }

    var subnetLabel: String {
        guard let s = sweep else { return ip }
        return "\(IPv4.string(s.base))/\(s.prefix)"
    }

    static func sweepRange(ip: UInt32, mask: UInt32) -> (base: UInt32, prefix: Int) {
        let prefix = max(mask.nonzeroBitCount, 24)
        let m = UInt32.max << UInt32(32 - prefix)
        return (ip & m, prefix)
    }

    /// Host addresses to probe (no network/broadcast address, not us).
    var hosts: [UInt32] {
        guard let s = sweep, s.prefix <= 30, let own = IPv4.parse(ip) else { return [] }
        let size = UInt32(1) << UInt32(32 - s.prefix)
        return (1..<(size - 1)).map { s.base + $0 }.filter { $0 != own }
    }

    func contains(_ address: String) -> Bool {
        guard let s = sweep, let a = IPv4.parse(address) else { return false }
        let m = UInt32.max << UInt32(32 - s.prefix)
        return a & m == s.base
    }

    /// Primary LAN interface. When a VPN tunnel owns the default route, falls back to the first
    /// physical interface with an IPv4 address and its scoped default gateway.
    static func current() async -> NetworkInfo? {
        var route = RouteInfo.parse(await Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 5))
        if !(route.interface?.hasPrefix("en") ?? false), let lan = physicalIPv4Interface() {
            route = RouteInfo.parse(await Shell.run("/sbin/route", ["-n", "get", "-ifscope", lan, "default"], timeout: 5))
            if route.interface == nil { route.interface = lan }
        }
        guard let iface = route.interface else { return nil }
        var info: NetworkInfo?
        var mac: String?
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard String(cString: ifa.ifa_name) == iface, let sa = ifa.ifa_addr else { continue }
            switch Int32(sa.pointee.sa_family) {
            case AF_INET:
                guard let mask = ifa.ifa_netmask else { continue }
                info = NetworkInfo(interface: iface, ip: ipString(sa), netmask: ipString(mask), gateway: route.gateway)
            case AF_LINK:
                mac = linkAddress(sa)
            default: break
            }
        }
        info?.mac = mac
        // Scans bind to the LAN interface (bypassing any VPN), so only ever run them on a private network.
        guard let result = info, IPv4.isPrivate(result.ip), !result.hosts.isEmpty else { return nil }
        return result
    }

    /// First `en*` interface with a non-link-local IPv4 address.
    static func physicalIPv4Interface() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: p.pointee.ifa_name)
            guard name.hasPrefix("en"), let sa = p.pointee.ifa_addr, Int32(sa.pointee.sa_family) == AF_INET,
                  !ipString(sa).hasPrefix("169.254.") else { continue }
            return name
        }
        return nil
    }

    private static func ipString(_ sa: UnsafeMutablePointer<sockaddr>) -> String {
        sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { IPv4.string(UInt32(bigEndian: $0.pointee.sin_addr.s_addr)) }
    }

    private static func linkAddress(_ sa: UnsafeMutablePointer<sockaddr>) -> String? {
        let dl = UnsafeRawPointer(sa).assumingMemoryBound(to: sockaddr_dl.self)
        guard dl.pointee.sdl_alen == 6, let off = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) else { return nil }
        // Raw offset: a long interface name pushes the address past the 12-byte sdl_data tuple.
        let bytes = UnsafeRawPointer(sa).advanced(by: off + Int(dl.pointee.sdl_nlen)).assumingMemoryBound(to: UInt8.self)
        return (0..<6).map { String(format: "%02x", bytes[$0]) }.joined(separator: ":")
    }
}

enum Sweeper {
    /// Sends one tiny UDP datagram (discard port) to every host so the kernel ARPs for each. No ports are probed.
    static func sweep(_ net: NetworkInfo) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                sweepSync(hosts: net.hosts, interface: net.interface)
                cont.resume()
            }
        }
    }

    private static func sweepSync(hosts: [UInt32], interface: String) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var index = if_nametoindex(interface)
        // Stay on Wi-Fi/Ethernet even when a VPN owns the default route.
        if index != 0 { setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) }
        var byte: UInt8 = 0
        for host in hosts {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(9).bigEndian
            addr.sin_addr.s_addr = host.bigEndian
            for _ in 0..<5 {
                let n = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, &byte, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                // Full ARP/send queue: back off briefly. Any other error (host down, no route) is fine to skip.
                if n >= 0 || (errno != ENOBUFS && errno != EAGAIN) { break }
                usleep(3000)
            }
        }
    }
}

/// Newer macOS hides the ARP table and MACs from unprivileged apps, so presence comes from these instead.
enum RouterDNS {
    /// PTR-sweeps the subnet against the router's DNS, which answers with DHCP lease hostnames. ip → name.
    static func names(for ips: [String], gateway: String?) async -> [String: String] {
        guard let gateway, IPv4.isPrivate(gateway), !ips.isEmpty else { return [:] }
        let chunks = stride(from: 0, to: ips.count, by: 32).map { Array(ips[$0..<min($0 + 32, ips.count)]) }
        return await withTaskGroup(of: [String: String].self) { group in
            for chunk in chunks {
                group.addTask {
                    let args = ["+noall", "+answer", "+time=1", "+tries=2", "@\(gateway)"] + chunk.flatMap { ["-x", $0] }
                    return parseAnswers(await Shell.run("/usr/bin/dig", args, timeout: 90))
                }
            }
            return await group.reduce(into: [:]) { $0.merge($1) { a, _ in a } }
        }
    }

    /// `181.8.168.192.in-addr.arpa. 0 IN PTR Pixel-7a.` → ["192.168.8.181": "Pixel-7a"]
    static func parseAnswers(_ output: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let f = line.split(whereSeparator: \.isWhitespace)
            guard f.count >= 5, f[3] == "PTR", f[0].hasSuffix(".in-addr.arpa.") else { continue }
            let octets = f[0].dropLast(".in-addr.arpa.".count).split(separator: ".").reversed().joined(separator: ".")
            if IPv4.parse(octets) != nil, let name = DeviceNaming.cleanHost(String(f[4])) { out[octets] = name }
        }
        return out
    }
}

enum PingSweep {
    /// IPs that answer one ICMP echo. Many phones sleep and ignore pings, so this only adds to other sources.
    static func responders(_ ips: [String], count: Int = 1, timeout: Int = 2, concurrency: Int = 48) async -> Set<String> {
        await withTaskGroup(of: String?.self) { group in
            var found = Set<String>()
            var pending = ips[...]
            func next() {
                guard let ip = pending.popFirst() else { return }
                group.addTask {
                    let out = await Shell.run("/sbin/ping", ["-c", "\(count)", "-i", "0.5", "-t", "\(timeout)", "-q", ip], timeout: Double(timeout + 2))
                    return out.contains(" 0 packets received") || !out.contains("packets received") ? nil : ip
                }
            }
            for _ in 0..<concurrency { next() }
            for await ip in group {
                if let ip { found.insert(ip) }
                next()
            }
            return found
        }
    }
}

enum ReverseDNS {
    /// Asks the router's DNS directly: it knows DHCP hostnames ("Pixel-7a"), and a VPN usually sends system DNS elsewhere.
    static func viaRouter(_ ip: String, gateway: String?) async -> String? {
        guard let gateway, IPv4.isPrivate(gateway) else { return nil }
        let out = await Shell.run("/usr/bin/dig", ["+short", "+time=1", "+tries=2", "-x", ip, "@\(gateway)"], timeout: 6)
        return parseDig(out)
    }

    static func parseDig(_ output: String) -> String? {
        DeviceNaming.cleanHost(output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix(";") })
    }

    /// PTR lookup with a hard timeout (getnameinfo cannot be cancelled, so the loser of the race is simply ignored).
    static func lookup(_ ip: String, timeout: TimeInterval = 2) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let once = Once(cont)
            DispatchQueue.global(qos: .utility).async { once.resume(blockingLookup(ip)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
        }
    }

    private static func blockingLookup(_ ip: String) -> String? {
        guard let v = IPv4.parse(ip) else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = v.bigEndian
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        return rc == 0 ? DeviceNaming.cleanHost(String(cString: host)) : nil
    }

    private final class Once: @unchecked Sendable { // all state is behind `lock`
        private let lock = NSLock()
        private var cont: CheckedContinuation<String?, Never>?
        init(_ c: CheckedContinuation<String?, Never>) { cont = c }
        func resume(_ v: String?) {
            lock.lock()
            let c = cont
            cont = nil
            lock.unlock()
            c?.resume(returning: v)
        }
    }
}
