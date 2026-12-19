import Foundation

/// Persisted per-MAC memory (UserDefaults `devices.records`).
struct DeviceRecord: Codable, Equatable {
    var customName: String?
    var trusted = false
    /// Joined after the first scan and not yet trusted; drives the "New" badge.
    var isNew = false
    var firstSeen: Date
    var lastSeen: Date
    var lastIP: String?
    var lastKnownName: String?
    var vendor: String?
    var symbol: String?
}

/// One device observed during a scan.
struct ScanHit: Equatable {
    var mac: String
    var ip: String
    var bonjourName: String?
    var dnsName: String?
    var services: Set<String> = []
    var isSelf = false
    var isGateway = false

    var liveName: String? { bonjourName ?? dnsName }
}

/// What the UI renders: a scan hit (or an offline record) merged with its persisted record.
struct LANDevice: Identifiable, Equatable {
    var id: String { mac }
    var mac: String
    var ip: String
    var name: String?
    var customName: String?
    var vendor: String?
    var symbol: String
    var isOnline: Bool
    var isSelf = false
    var isGateway = false
    var isNew = false
    var trusted = false
    var firstSeen: Date
    var lastSeen: Date

    /// False when `mac` is a fallback key ("name:…", "ip:…", "self") because macOS hid the address.
    var hasMAC: Bool { MAC.normalize(mac) != nil }
    var isPrivateMAC: Bool { hasMAC && OUI.isPrivate(mac) }
    var vendorLabel: String { isPrivateMAC ? "Private address" : (vendor ?? (hasMAC ? "Unknown vendor" : "Vendor unknown")) }
    var displayName: String { DeviceNaming.displayName(custom: customName, name: name, vendor: vendor, ip: ip) }
}

enum DeviceNaming {
    /// custom > Bonjour/DNS name > vendor > IP
    static func displayName(custom: String?, name: String?, vendor: String?, ip: String) -> String {
        custom.nonEmpty ?? name.nonEmpty ?? vendor.nonEmpty ?? ip
    }

    /// "Ashens-iPhone.local." -> "Ashens-iPhone". Rejects empty and purely numeric results.
    static func cleanHost(_ host: String?) -> String? {
        guard var h = host?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        while h.hasSuffix(".") { h.removeLast() }
        if let dot = h.firstIndex(of: ".") { h = String(h[..<dot]) }
        guard !h.isEmpty, !h.allSatisfy(\.isNumber) else { return nil }
        return h
    }

    /// RAOP instances look like "5855CA1234AB@Living Room".
    static func cleanServiceName(_ name: String) -> String? {
        var n = name
        if let at = n.firstIndex(of: "@"), n[..<at].count == 12, n[..<at].allSatisfy(\.isHexDigit) {
            n = String(n[n.index(after: at)...])
        }
        n = n.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? nil : n
    }

    static func alertText(name: String?, vendor: String?, ip: String) -> String {
        "New device joined your Wi-Fi: \(name.nonEmpty ?? vendor.nonEmpty ?? "Unknown device") (\(ip))"
    }
}

extension Optional where Wrapped == String {
    var nonEmpty: String? {
        guard let s = self?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }
}

/// Known-device list + the "first scan seeds silently" rule, kept free of UI so it can be tested.
struct DeviceStore {
    static let recordsKey = "devices.records"
    static let seededKey = "devices.seeded"

    private let defaults: UserDefaults
    private(set) var records: [String: DeviceRecord]
    private(set) var seeded: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        records = defaults.data(forKey: Self.recordsKey).flatMap { try? JSONDecoder().decode([String: DeviceRecord].self, from: $0) } ?? [:]
        seeded = defaults.bool(forKey: Self.seededKey)
    }

    /// Merges a scan into the store and returns the hits that are new and worth an alert.
    mutating func apply(_ hits: [ScanHit], now: Date) -> [ScanHit] {
        let silent = !seeded
        var fresh: [ScanHit] = []
        for h in hits {
            let vendor = OUI.vendor(forMAC: h.mac)
            let symbol = DeviceKind.symbol(name: h.liveName, vendor: vendor, services: h.services, isGateway: h.isGateway, isSelf: h.isSelf)
            if var r = records[h.mac] {
                r.lastSeen = now
                r.lastIP = h.ip
                r.lastKnownName = h.liveName ?? r.lastKnownName
                r.vendor = vendor ?? r.vendor
                r.symbol = symbol
                records[h.mac] = r
            } else {
                records[h.mac] = DeviceRecord(isNew: !silent, firstSeen: now, lastSeen: now, lastIP: h.ip, lastKnownName: h.liveName, vendor: vendor, symbol: symbol)
                if !silent { fresh.append(h) }
            }
        }
        // A scan that only saw this Mac and the router usually means Local Network access is still pending,
        // so keep seeding until a real peer shows up; otherwise every device would alert on the next scan.
        if hits.contains(where: { !$0.isSelf && !$0.isGateway }) { seeded = true }
        save()
        return fresh
    }

    mutating func rename(_ mac: String, to name: String) {
        guard records[mac] != nil else { return }
        records[mac]?.customName = Optional(name).nonEmpty
        save()
    }

    mutating func setTrusted(_ mac: String, _ trusted: Bool) {
        guard records[mac] != nil else { return }
        records[mac]?.trusted = trusted
        if trusted { records[mac]?.isNew = false }
        save()
    }

    mutating func reset() {
        records = [:]
        seeded = false
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.recordsKey)
        defaults.set(seeded, forKey: Self.seededKey)
    }
}

/// Picks an SF Symbol from whatever hints we have. First match wins.
enum DeviceKind {
    static func symbol(name: String?, vendor: String?, services: Set<String>, isGateway: Bool, isSelf: Bool) -> String {
        if isGateway { return "wifi.router" }
        let text = ((name ?? "") + " " + (vendor ?? "")).lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        func svc(_ s: String...) -> Bool { s.contains { services.contains($0) } }

        if has("iphone") { return "iphone" }
        if has("ipad") { return "ipad" }
        if has("watch") { return "applewatch" }
        if has("homepod") { return "homepod" }
        if has("macbook") { return "laptopcomputer" }
        if has("imac", "mac mini", "mac-mini", "macmini", "mac studio", "mac pro") { return "desktopcomputer" }
        if isSelf { return "laptopcomputer" }
        if has("playstation", "xbox", "nintendo", "switch") { return "gamecontroller" }
        if has("printer", "laserjet", "officejet", "deskjet", "canon", "epson", "brother", "xerox", "lexmark") || svc("_ipp._tcp", "_printer._tcp") { return "printer" }
        if has("camera", "webcam", "wyze", "hikvision", "reolink", "ring-", "cam-") { return "camera" }
        if has("apple tv", "appletv", "chromecast", "roku", "bravia", "firetv", "fire tv", "tizen", "webos", "vizio", "hisense") || has(" tv", "-tv", "tv-") || text.hasPrefix("tv") || svc("_googlecast._tcp") { return "tv" }
        if has("sonos", "bose", "echo", "speaker") { return "hifispeaker" }
        if has("espressif", "tuya", "signify", "philips", "shelly", "hue", "bulb", "plug") { return "lightbulb" }
        if has("raspberry") { return "desktopcomputer" }
        if has("intel", "dell", "lenovo", "microsoft", "hewlett", "hp inc") { return "laptopcomputer" }
        if has("tp-link", "netgear", "asus", "d-link", "ubiquiti", "linksys", "zyxel", "mikrotik", "tenda", "cisco", "belkin") { return "wifi" }
        if has("samsung", "xiaomi", "huawei", "oneplus", "oppo", "motorola", "google") { return svc("_airplay._tcp") ? "tv" : "iphone" }
        if has("apple") {
            if svc("_smb._tcp", "_ssh._tcp", "_sleep-proxy._udp") { return "laptopcomputer" }
            return svc("_airplay._tcp") && !svc("_companion-link._tcp") ? "tv" : "iphone"
        }
        return "questionmark.circle"
    }
}
