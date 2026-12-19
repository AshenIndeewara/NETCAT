import Foundation

enum WiFiBand: String, Sendable, Equatable {
    case band2_4GHz = "2.4 GHz"
    case band5GHz = "5 GHz"
    case band6GHz = "6 GHz"
    case unknown = "Unknown"
}

enum SignalQuality: String, Sendable, Equatable {
    case excellent = "Excellent"
    case good = "Good"
    case fair = "Fair"
    case poor = "Poor"
}

struct WiFiSnapshot: Sendable, Equatable {
    var interfaceName: String
    var powerOn: Bool
    var isConnected: Bool
    var ssid: String?
    var rssi: Int
    var noise: Int
    var channelNumber: Int
    var channelBand: WiFiBand
    var channelWidth: String
    var transmitRate: Double
    var security: String

    var snr: Int { rssi - noise }
    var signalQuality: SignalQuality { HealthLogic.signalQuality(rssi: rssi) }
    var signalFraction: Double { HealthLogic.signalFraction(rssi: rssi) }
}

struct NearbyNetwork: Identifiable, Sendable, Equatable {
    let id = UUID()
    var ssid: String?
    var rssi: Int
    var channel: Int
    var band: WiFiBand

    var signalFraction: Double { HealthLogic.signalFraction(rssi: rssi) }
}

struct HealthRouteInfo: Sendable, Equatable {
    var gateway: String?
    var interface: String?
    var isVPN: Bool { HealthLogic.isVPNInterface(interface) }
}

enum DiagnosisSeverity: Sendable, Equatable {
    case healthy
    case warning
    case poor
    case pending
}

struct ConnectionDiagnosis: Sendable, Equatable {
    var message: String
    var severity: DiagnosisSeverity
}

struct PublicIPInfo: Decodable, Sendable, Equatable {
    var ip: String
    var org: String?
    var city: String?
    var country: String?

    var isp: String? { HealthLogic.cleanISP(org) }

    /// Decodes `https://speed.cloudflare.com/meta` (no key, no rate limit, unlike ipinfo.io behind shared VPN exits).
    static func fromCloudflareMeta(_ data: Data) -> PublicIPInfo? {
        struct Meta: Decodable { var clientIp: String?; var asOrganization: String?; var city: String?; var country: String? }
        guard let m = try? JSONDecoder().decode(Meta.self, from: data), let ip = m.clientIp, !ip.isEmpty else { return nil }
        return PublicIPInfo(ip: ip, org: m.asOrganization, city: m.city, country: m.country)
    }

    var location: String? {
        let parts = [city, country].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

enum SpeedTestPhase: Equatable, Sendable {
    case idle
    case latency
    case download
    case upload
    case done
    case failed(String)

    var isRunning: Bool {
        switch self {
        case .latency, .download, .upload: true
        case .idle, .done, .failed: false
        }
    }

    var label: String {
        switch self {
        case .idle: "Ready to test"
        case .latency: "Measuring latency…"
        case .download: "Testing download…"
        case .upload: "Testing upload…"
        case .done: "Speed test complete"
        case .failed(let reason): reason
        }
    }
}

struct SpeedTestResult: Codable, Sendable, Equatable {
    static let defaultsKey = "health.lastSpeedTest"

    var date: Date
    var pingMs: Double
    var downloadMbps: Double
    var uploadMbps: Double

    var downloadMBps: Double { HealthLogic.mbPerSec(fromMbps: downloadMbps) }
    var uploadMBps: Double { HealthLogic.mbPerSec(fromMbps: uploadMbps) }

    static func load(from defaults: UserDefaults = .standard) -> SpeedTestResult? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(SpeedTestResult.self, from: data)
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

/// Tracks consecutive high-ping samples and enforces a 10-minute alert cooldown.
struct PingAlertTracker: Sendable {
    static let requiredStreak = 3
    static let cooldown: TimeInterval = 600

    private(set) var consecutiveHighCount = 0
    private(set) var lastAlertDate: Date?

    mutating func record(
        pingMs: Double?,
        enabled: Bool,
        thresholdMs: Double,
        now: Date = Date()
    ) -> Bool {
        guard enabled, thresholdMs > 0 else {
            consecutiveHighCount = 0
            return false
        }
        guard let pingMs, pingMs > thresholdMs else {
            consecutiveHighCount = 0
            return false
        }
        consecutiveHighCount += 1
        guard consecutiveHighCount >= Self.requiredStreak else { return false }
        if let lastAlertDate, now.timeIntervalSince(lastAlertDate) < Self.cooldown {
            return false
        }
        lastAlertDate = now
        consecutiveHighCount = 0
        return true
    }
}

/// Pure parsing and decision helpers, separated for deterministic testing.
enum HealthLogic {
    static func signalQuality(rssi: Int) -> SignalQuality {
        if rssi > -55 { return .excellent }
        if rssi > -67 { return .good }
        if rssi > -75 { return .fair }
        return .poor
    }

    /// Maps RSSI (-90...-50 dBm) onto 0.15...1.0 for SF Symbol `wifi` variableValue bars.
    static func signalFraction(rssi: Int) -> Double {
        min(1.0, max(0.15, Double(rssi + 90) / 40.0))
    }

    static func parseRoute(_ output: String) -> HealthRouteInfo {
        var gateway: String?
        var interface: String?
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let rest = value(after: "gateway:", in: line) {
                // Point-to-point/link routes (e.g. `link#18`) are not pingable IP gateways.
                if !rest.isEmpty && !rest.hasPrefix("link#") {
                    gateway = rest
                }
            } else if let rest = value(after: "interface:", in: line), !rest.isEmpty {
                interface = rest
            }
        }
        return HealthRouteInfo(gateway: gateway, interface: interface)
    }

    static func isVPNInterface(_ interface: String?) -> Bool {
        guard let name = interface?.lowercased() else { return false }
        return name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")
    }

    static func parsePingMs(_ output: String) -> Double? {
        guard let range = output.range(of: "time=") else { return nil }
        let tail = output[range.upperBound...]
        let numStr = tail.prefix { $0.isNumber || $0 == "." }
        guard !numStr.isEmpty else { return nil }
        return Double(numStr)
    }

    static func lossFraction(samples: [Double?]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let lost = samples.reduce(0) { $0 + ($1 == nil ? 1 : 0) }
        return Double(lost) / Double(samples.count)
    }

    static func diagnose(
        gateway: [Double?],
        internet: [Double?],
        hasGateway: Bool,
        isOnline: Bool
    ) -> ConnectionDiagnosis {
        guard isOnline else {
            return ConnectionDiagnosis(message: "Offline", severity: .poor)
        }
        let recentInternet = Array(internet.suffix(6))
        guard !recentInternet.isEmpty else {
            return ConnectionDiagnosis(message: "Checking connection…", severity: .pending)
        }

        if hasGateway {
            let recentGateway = Array(gateway.suffix(6))
            if !recentGateway.isEmpty {
                let gwLoss = lossFraction(samples: recentGateway)
                let gwMedian = median(recentGateway.compactMap { $0 })
                if gwLoss >= 0.2 || (gwMedian ?? .infinity) > 30 {
                    return ConnectionDiagnosis(message: "Your Wi-Fi is the bottleneck", severity: .poor)
                }
            }
        }

        let inetLoss = lossFraction(samples: recentInternet)
        let inetMedian = median(recentInternet.compactMap { $0 })
        if inetLoss >= 0.2 || (inetMedian ?? .infinity) > 100 {
            return ConnectionDiagnosis(message: "Your ISP or VPN is slow", severity: .warning)
        }

        return ConnectionDiagnosis(message: "Connection looks healthy", severity: .healthy)
    }

    static func channelAdvice(
        currentChannel: Int,
        currentBand: WiFiBand,
        nearby: [NearbyNetwork]
    ) -> String? {
        guard currentChannel > 0, currentBand != .unknown else { return nil }
        let sameBand = nearby.filter { $0.band == currentBand }
        guard !sameBand.isEmpty else { return nil }

        var counts: [Int: Int] = [:]
        for net in sameBand {
            counts[net.channel, default: 0] += 1
        }

        let candidates: [Int]
        switch currentBand {
        case .band2_4GHz:
            candidates = [1, 6, 11]
        case .band5GHz:
            let standard5GHz = [36, 40, 44, 48, 149, 153, 157, 161, 165]
            candidates = Array(Set(standard5GHz + Array(counts.keys) + [currentChannel])).sorted()
        case .band6GHz:
            candidates = Array(Set(Array(counts.keys) + [currentChannel])).sorted()
        case .unknown:
            return nil
        }

        let currentCount = counts[currentChannel, default: 0]
        // Prefer keeping the current channel when tied for the lowest count.
        guard let best = candidates.min(by: { lhs, rhs in
            let lc = counts[lhs, default: 0], rc = counts[rhs, default: 0]
            if lc != rc { return lc < rc }
            if lhs == currentChannel { return true }
            if rhs == currentChannel { return false }
            return lhs < rhs
        }) else { return nil }

        let bestCount = counts[best, default: 0]
        let isNonStandard24 = currentBand == .band2_4GHz && !candidates.contains(currentChannel)

        if best != currentChannel && (bestCount < currentCount || isNonStandard24) {
            if isNonStandard24 && currentCount == 0 {
                return "Channel \(currentChannel) overlaps adjacent channels. Channel \(best) is cleaner."
            }
            let noun = currentCount == 1 ? "network" : "networks"
            return "Channel \(currentChannel) is crowded (\(currentCount) \(noun)). Channel \(best) is quieter."
        }

        let noun = currentCount == 1 ? "network" : "networks"
        return "Channel \(currentChannel) looks clear (\(currentCount) \(noun))."
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    static func mbps(bytes: Int64, seconds: TimeInterval) -> Double {
        guard bytes > 0, seconds > 0 else { return 0 }
        return (Double(bytes) * 8.0) / (seconds * 1_000_000.0)
    }

    static func mbPerSec(fromMbps mbps: Double) -> Double {
        mbps / 8.0
    }

    /// Strips the leading ASN token from ipinfo.io `org` strings (e.g. "AS13335 Cloudflare, Inc.").
    static func cleanISP(_ org: String?) -> String? {
        guard let raw = org?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("AS"), let space = raw.firstIndex(of: " ") {
            let asnDigits = raw[raw.index(raw.startIndex, offsetBy: 2)..<space]
            if !asnDigits.isEmpty && asnDigits.allSatisfy(\.isNumber) {
                let name = raw[raw.index(after: space)...].trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? raw : name
            }
        }
        return raw
    }

    private static func value(after prefix: String, in line: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    }
}
