import Foundation

struct HostStat: Identifiable, Equatable {
    var id: String { ip }
    let ip: String
    /// Reverse-DNS name.
    var name: String?
    /// Company owning the IP's network ("Google"), from the ASN lookup.
    var owner: String?
    /// Website name seen in the TLS handshake ("www.youtube.com").
    var domain: String?

    var displayName: String { domain ?? name ?? ip }
    var bytesIn: UInt64 = 0
    var bytesOut: UInt64 = 0
    var processes: Set<String> = []
    var firstSeen: Date
    var lastSeen: Date
    var rateIn = 0.0
    var rateOut = 0.0
}

struct AppStat: Identifiable, Equatable {
    var id: String { name }
    let name: String
    var bundlePath: String?
    var bytesIn: UInt64 = 0
    var bytesOut: UInt64 = 0
    var hosts: Set<String> = []
    var firstSeen: Date
    var lastSeen: Date
    var rateIn = 0.0
    var rateOut = 0.0
}

/// Running totals since launch or the last reset.
struct TrafficSession: Equatable {
    var startedAt = Date()
    var hosts: [String: HostStat] = [:]
    var apps: [String: AppStat] = [:]
    var totalIn: UInt64 = 0
    var totalOut: UInt64 = 0

    /// Adds one sample's deltas. Rates are recomputed from this sample only, so idle hosts drop to zero.
    mutating func add(_ deltas: [TrafficDelta], bundlePaths: [String: String] = [:], at now: Date, elapsed: TimeInterval) {
        for i in hosts.values.indices { hosts.values[i].rateIn = 0; hosts.values[i].rateOut = 0 }
        for i in apps.values.indices { apps.values[i].rateIn = 0; apps.values[i].rateOut = 0 }
        let seconds = max(elapsed, 0.001)
        for d in deltas {
            totalIn += d.bytesIn
            totalOut += d.bytesOut

            var h = hosts[d.host] ?? HostStat(ip: d.host, firstSeen: now, lastSeen: now)
            if let name = d.hostName { h.name = name }
            h.bytesIn += d.bytesIn
            h.bytesOut += d.bytesOut
            h.processes.insert(d.process)
            h.lastSeen = now
            h.rateIn += Double(d.bytesIn) / seconds
            h.rateOut += Double(d.bytesOut) / seconds
            hosts[d.host] = h

            var a = apps[d.process] ?? AppStat(name: d.process, firstSeen: now, lastSeen: now)
            if let path = bundlePaths[d.process] { a.bundlePath = path }
            a.bytesIn += d.bytesIn
            a.bytesOut += d.bytesOut
            a.hosts.insert(d.host)
            a.lastSeen = now
            a.rateIn += Double(d.bytesIn) / seconds
            a.rateOut += Double(d.bytesOut) / seconds
            apps[d.process] = a
        }
    }
}
