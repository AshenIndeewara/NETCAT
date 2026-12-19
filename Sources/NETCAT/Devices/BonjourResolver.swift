import Foundation

/// Browses the Bonjour service types declared in Info.plist and maps resolved IPv4 addresses to friendly names.
/// NetService needs the main run loop, so `run` is main-actor; the delegate callbacks arrive on the main thread.
final class BonjourResolver: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    struct Hit: Equatable {
        var name: String
        var rank: Int
    }

    struct Result {
        var names: [String: [Hit]] = [:]
        var services: [String: Set<String>] = [:]

        func bestName(for ip: String) -> String? {
            var best: Hit?
            for h in names[ip] ?? [] where h.rank > (best?.rank ?? -1) { best = h }
            return best?.name
        }
    }

    /// Higher rank = more likely to be the name the owner gave the device.
    static let ranks: [String: Int] = [
        "_companion-link._tcp": 4, "_device-info._tcp": 4, "_smb._tcp": 4, "_airplay._tcp": 3, "_raop._tcp": 3,
        "_googlecast._tcp": 3, "_homekit._tcp": 2, "_ipp._tcp": 2, "_printer._tcp": 2,
        "_http._tcp": 1, "_ssh._tcp": 1, "_spotify-connect._tcp": 1, "_sleep-proxy._udp": 0,
    ]

    private var browsers: [NetServiceBrowser] = []
    private var pending: [NetService] = []
    private var seen = Set<String>()
    private var result = Result()

    @MainActor
    func run(browse: TimeInterval = 4, grace: TimeInterval = 2.5) async -> Result {
        for type in Self.ranks.keys {
            let b = NetServiceBrowser()
            b.delegate = self
            b.searchForServices(ofType: type + ".", inDomain: "local.")
            browsers.append(b)
        }
        try? await Task.sleep(for: .seconds(browse))
        browsers.forEach { $0.stop() }
        browsers = []
        let deadline = Date().addingTimeInterval(grace)
        while !pending.isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        pending.forEach { $0.stop() }
        pending = []
        return result
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard seen.insert(service.type + service.name).inserted else { return }
        pending.append(service)
        service.delegate = self
        service.resolve(withTimeout: 3)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        pending.removeAll { $0 === sender }
        let type = sender.type.hasSuffix(".") ? String(sender.type.dropLast()) : sender.type
        let rank = Self.ranks[type] ?? 1
        let friendly = DeviceNaming.cleanServiceName(sender.name)
        let host = DeviceNaming.cleanHost(sender.hostName)
        for data in sender.addresses ?? [] {
            guard let ip = Self.ipv4(from: data) else { continue }
            if let friendly { result.names[ip, default: []].append(Hit(name: friendly, rank: rank)) }
            if let host { result.names[ip, default: []].append(Hit(name: host, rank: 1)) }
            result.services[ip, default: []].insert(type)
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        pending.removeAll { $0 === sender }
    }

    static func ipv4(from data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard raw.count >= MemoryLayout<sockaddr_in>.size else { return nil }
            let sin = raw.loadUnaligned(as: sockaddr_in.self)
            guard Int32(sin.sin_family) == AF_INET else { return nil }
            return IPv4.string(UInt32(bigEndian: sin.sin_addr.s_addr))
        }
    }
}
