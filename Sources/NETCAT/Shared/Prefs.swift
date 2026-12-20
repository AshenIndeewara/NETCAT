import SwiftUI

/// UserDefaults keys. Read with `@AppStorage(Pref.x)` using the default listed next to each key.
enum Pref {
    static let refreshInterval = "refreshInterval"          // Double, 2
    static let units = "units"                              // String Units, "bytes"
    static let menuBarStyle = "menuBarStyle"                // String MenuBarStyle, "full"
    static let theme = "theme"                              // String Theme, "system"
    static let accent = "accent"                            // String AccentPreset, "blue"
    static let customAccentHex = "customAccentHex"          // String, "#FF2D55"
    static let graphStyle = "graphStyle"                    // String GraphStyle, "line"
    static let density = "density"                          // String Density, "comfortable"
    static let hideLocalTraffic = "hideLocalTraffic"        // Bool, true
    static let autoScanDevices = "autoScanDevices"          // Bool, true
    static let deviceScanMinutes = "deviceScanMinutes"      // Int, 10
    static let newDeviceAlerts = "newDeviceAlerts"          // Bool, true
    static let dataCapEnabled = "dataCapEnabled"            // Bool, false
    static let dataCapGB = "dataCapGB"                      // Double, 100
    static let dataCapResetDay = "dataCapResetDay"          // Int, 1 (day of month)
    static let dataCapWarnPercent = "dataCapWarnPercent"    // Double, 80
    static let uploadAlertEnabled = "uploadAlertEnabled"    // Bool, true
    static let uploadAlertMBPerHour = "uploadAlertMBPerHour"// Double, 500
    static let pingAlertEnabled = "pingAlertEnabled"        // Bool, false
    static let pingAlertMs = "pingAlertMs"                  // Double, 150
    static let retentionDays = "retentionDays"              // Int, 30 (0 = forever)
    static let lookupOwners = "lookupOwners"                // Bool, true (company names via ASN DNS)
    static let sniffDomains = "sniffDomains"                // Bool, false (website names from TLS SNI, needs helper)
    static let trafficGrouping = "trafficGrouping"          // String TrafficGrouping, "none"
    static let latencyTarget = "latencyTarget"              // String host, LatencyTarget.default
    static let fahrenheit = "fahrenheit"                    // Bool, false
    static let menuBarTemp = "menuBarTemp"                  // Bool, false
    static let tempAlertEnabled = "tempAlertEnabled"        // Bool, false
    static let tempAlertC = "tempAlertC"                    // Double, 95 (°C)

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            refreshInterval: 2.0, units: Units.bytes.rawValue, menuBarStyle: MenuBarStyle.full.rawValue,
            theme: Theme.system.rawValue, accent: AccentPreset.blue.rawValue, customAccentHex: "#FF2D55",
            graphStyle: GraphStyle.line.rawValue, density: Density.comfortable.rawValue,
            hideLocalTraffic: true, autoScanDevices: true, deviceScanMinutes: 10, newDeviceAlerts: true,
            dataCapEnabled: false, dataCapGB: 100.0, dataCapResetDay: 1, dataCapWarnPercent: 80.0,
            uploadAlertEnabled: true, uploadAlertMBPerHour: 500.0, pingAlertEnabled: false, pingAlertMs: 150.0,
            retentionDays: 30, lookupOwners: true, sniffDomains: false, trafficGrouping: TrafficGrouping.none.rawValue,
            latencyTarget: LatencyTarget.default,
            fahrenheit: false, menuBarTemp: false, tempAlertEnabled: false, tempAlertC: 95.0,
        ])
    }
}

enum Units: String, CaseIterable, Identifiable { case bytes, bits; var id: String { rawValue } }
enum MenuBarStyle: String, CaseIterable, Identifiable {
    case full, arrows, graph, icon
    var id: String { rawValue }
    var label: String { ["full": "Speed text", "arrows": "Compact", "graph": "Mini graph", "icon": "Icon only"][rawValue]! }
}
enum Theme: String, CaseIterable, Identifiable { case system, light, dark; var id: String { rawValue } }
enum GraphStyle: String, CaseIterable, Identifiable { case line, bars; var id: String { rawValue } }
enum Density: String, CaseIterable, Identifiable { case comfortable, compact; var id: String { rawValue } }
enum TrafficGrouping: String, CaseIterable, Identifiable {
    case none, company, site
    var id: String { rawValue }
    var label: String { ["none": "No grouping", "company": "By company", "site": "By site"][rawValue]! }
}

enum AccentPreset: String, CaseIterable, Identifiable {
    case blue, green, purple, orange, pink, custom
    var id: String { rawValue }
    func color(customHex: String) -> Color {
        switch self {
        case .blue: .blue
        case .green: .green
        case .purple: .purple
        case .orange: .orange
        case .pink: .pink
        case .custom: Color(hex: customHex) ?? .pink
        }
    }
}

extension Color {
    init?(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#FF2D55" }
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

/// Host used for the internet latency check.
enum LatencyTarget {
    static let `default` = "1.1.1.1"

    static var current: String {
        UserDefaults.standard.string(forKey: Pref.latencyTarget).flatMap(normalize) ?? `default`
    }

    /// Accepts a hostname, IPv4 or IPv6 address, or a pasted URL ("https://example.com/path" → "example.com").
    /// Returns nil for anything else. The value reaches ping's argv, so a leading "-" must never pass.
    static func normalize(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = s.range(of: "://") { s = String(s[scheme.upperBound...]) }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") { s = String(s[s.index(after: s.startIndex)..<close]) }
        var v6 = in6_addr(), v4 = in_addr()
        if inet_pton(AF_INET6, s, &v6) == 1 || inet_pton(AF_INET, s, &v4) == 1 { return s }
        if let colon = s.lastIndex(of: ":") { s = String(s[..<colon]) } // host:port
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        guard s.count <= 253, labels.count >= 2, labels.allSatisfy({ label in
            (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }) else { return nil }
        return s
    }

    /// URL host form: IPv6 literals need brackets.
    static func urlHost(_ host: String) -> String { host.contains(":") ? "[\(host)]" : host }
}

/// Shared number formatting. Rates follow the user's bytes/bits setting.
enum Fmt {
    static func bytes<T: BinaryInteger>(_ n: T) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        if UserDefaults.standard.string(forKey: Pref.units) == Units.bits.rawValue {
            let bits = bytesPerSecond * 8
            let (v, u) = bits >= 1e9 ? (bits / 1e9, "Gbps") : bits >= 1e6 ? (bits / 1e6, "Mbps") : bits >= 1e3 ? (bits / 1e3, "Kbps") : (bits, "bps")
            return String(format: v >= 100 || u == "bps" ? "%.0f %@" : "%.1f %@", v, u)
        }
        let (v, u) = bytesPerSecond >= 1e9 ? (bytesPerSecond / 1e9, "GB/s") : bytesPerSecond >= 1e6 ? (bytesPerSecond / 1e6, "MB/s") : bytesPerSecond >= 1e3 ? (bytesPerSecond / 1e3, "KB/s") : (bytesPerSecond, "B/s")
        return String(format: v >= 100 || u == "B/s" ? "%.0f %@" : "%.1f %@", v, u)
    }

    static func percent(_ fraction: Double) -> String { String(format: "%.0f%%", fraction * 100) }

    /// "58°C" / "136°F", following the user's unit setting.
    static func temp(_ celsius: Double, unit: Bool = true) -> String {
        let f = UserDefaults.standard.bool(forKey: Pref.fahrenheit)
        return String(format: "%.0f°", f ? celsius * 9 / 5 + 32 : celsius) + (unit ? (f ? "F" : "C") : "")
    }
}
