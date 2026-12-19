import Foundation

/// One connection row from nettop, attributed to the process line above it. Counters are cumulative.
struct NettopConnection: Hashable, Sendable {
    var process: String
    var pid: Int32
    var local: String
    var remote: String
    var remoteHost: String
    var bytesIn: UInt64
    var bytesOut: UInt64

    var key: String { "\(process).\(pid)|\(local)|\(remote)" }
}

enum NettopParser {
    static let path = "/usr/bin/nettop"
    static let arguments = ["-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"]

    /// Parses `nettop -L 1 -x -J bytes_in,bytes_out` CSV. Rows with a wildcard remote or empty counters are dropped.
    static func parse(_ text: String) -> [NettopConnection] {
        var result: [NettopConnection] = []
        var process: (name: String, pid: Int32)?
        for line in text.split(whereSeparator: \.isNewline) {
            var fields = line.split(separator: ",", omittingEmptySubsequences: false)
            if fields.last?.isEmpty == true { fields.removeLast() }
            guard fields.count >= 3 else { continue }
            let label = fields.dropLast(2).joined(separator: ",")
            if let (local, remote, host) = endpoints(label) {
                guard let process, host != "*", !host.isEmpty,
                      let bytesIn = UInt64(fields[fields.count - 2]), let bytesOut = UInt64(fields[fields.count - 1])
                else { continue }
                result.append(NettopConnection(process: process.name, pid: process.pid, local: local, remote: remote,
                                               remoteHost: host, bytesIn: bytesIn, bytesOut: bytesOut))
            } else if let dot = label.lastIndex(of: "."), let pid = Int32(label[label.index(after: dot)...]) {
                process = (String(label[..<dot]), pid)
            } else {
                process = nil
            }
        }
        return result
    }

    /// `tcp4 1.2.3.4:5<->6.7.8.9:443` → (local, remote, remote host). IPv6 rows separate the port with the last '.'.
    static func endpoints(_ label: String) -> (local: String, remote: String, host: String)? {
        guard let space = label.firstIndex(of: " ") else { return nil }
        let proto = label[..<space]
        guard ["tcp4", "tcp6", "udp4", "udp6"].contains(proto) else { return nil }
        let pair = label[label.index(after: space)...].components(separatedBy: "<->")
        guard pair.count == 2 else { return nil }
        let separator: Character = proto.hasSuffix("6") ? "." : ":"
        var host = pair[1].lastIndex(of: separator).map { String(pair[1][..<$0]) } ?? pair[1]
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        return (pair[0], pair[1], host)
    }

    /// Loopback, link-local, multicast and private-LAN addresses.
    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased()
        if h.hasPrefix("::ffff:"), h.contains(".") { return isLocal(String(h.dropFirst(7))) }
        if h.contains(":") {
            return h == "::1" || h == "::" || ["fe8", "fe9", "fea", "feb", "ff", "fc", "fd"].contains { h.hasPrefix($0) }
        }
        let o = h.split(separator: ".").compactMap { UInt8($0) }
        guard o.count == 4 else { return false }
        switch (o[0], o[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168): return true
        case (224..., _): return true // 224/4 multicast plus 240/4 reserved and broadcast
        default: return false
        }
    }
}

/// Turns nettop's cumulative per-connection counters into per-sample deltas.
struct ConnectionDeltaTracker {
    private var last: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private(set) var hasBaseline = false

    /// Connections whose counters are replaced by the change since the previous call, zero changes dropped.
    /// The first call only records a baseline and returns nothing.
    mutating func ingest(_ connections: [NettopConnection]) -> [NettopConnection] {
        var current: [String: NettopConnection] = [:]
        for c in connections {
            if var existing = current[c.key] {
                existing.bytesIn += c.bytesIn
                existing.bytesOut += c.bytesOut
                current[c.key] = existing
            } else {
                current[c.key] = c
            }
        }
        defer {
            last = current.mapValues { ($0.bytesIn, $0.bytesOut) }
            hasBaseline = true
        }
        guard hasBaseline else { return [] }
        return current.values.compactMap { c in
            let previous = last[c.key]
            var d = c
            d.bytesIn = Self.delta(c.bytesIn, previous?.bytesIn)
            d.bytesOut = Self.delta(c.bytesOut, previous?.bytesOut)
            return d.bytesIn == 0 && d.bytesOut == 0 ? nil : d
        }
    }

    /// A counter that went backwards belongs to a new connection reusing the key, so it counts in full.
    static func delta(_ current: UInt64, _ previous: UInt64?) -> UInt64 {
        guard let previous, current >= previous else { return current }
        return current - previous
    }
}
