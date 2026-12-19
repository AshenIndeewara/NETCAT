import Foundation

struct HistoryCounts: Equatable, Sendable {
    var down: Int64 = 0
    var up: Int64 = 0
    var total: Int64 { down + up }

    mutating func add(down d: Int64, up u: Int64) {
        down += d
        up += u
    }
}

struct HistoryHostKey: Hashable, Sendable {
    var ts: Int64
    var host: String
    var process: String
}

struct HistoryHostCounts: Equatable, Sendable {
    var hostName: String?
    var counts = HistoryCounts()
}

struct HistoryBucket: Identifiable, Equatable, Sendable {
    var start: Date
    var end: Date
    var counts: HistoryCounts
    var id: Date { start }
}

struct HistoryUsageRow: Identifiable, Equatable, Sendable {
    var name: String
    var counts: HistoryCounts
    var id: String { name }
}

struct HistorySummary: Equatable, Sendable {
    var range: HistoryRange
    var buckets: [HistoryBucket]
    var apps: [HistoryUsageRow]
    var domains: [HistoryUsageRow]
    var cap: HistoryDataCap?

    var totals: HistoryCounts {
        buckets.reduce(into: HistoryCounts()) { $0.add(down: $1.counts.down, up: $1.counts.up) }
    }
}

enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case today, week, month, year
    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .week: "7 Days"
        case .month: "30 Days"
        case .year: "12 Months"
        }
    }

    var caption: String {
        switch self {
        case .today: "Today"
        case .week: "Last 7 days"
        case .month: "Last 30 days"
        case .year: "Last 12 months"
        }
    }

    var unit: Calendar.Component {
        switch self {
        case .today: .hour
        case .week, .month: .day
        case .year: .month
        }
    }

    /// Contiguous local-time buckets ending with the current hour/day/month (DST-aware).
    func buckets(now: Date, calendar: Calendar = .current) -> [DateInterval] {
        let today = calendar.startOfDay(for: now)
        let start: Date, end: Date
        switch self {
        case .today:
            start = today
            end = calendar.date(byAdding: .day, value: 1, to: today)!
        case .week, .month:
            start = calendar.date(byAdding: .day, value: self == .week ? -6 : -29, to: today)!
            end = calendar.date(byAdding: .day, value: 1, to: today)!
        case .year:
            let month = calendar.dateInterval(of: .month, for: now)!
            start = calendar.date(byAdding: .month, value: -11, to: month.start)!
            end = month.end
        }
        var result: [DateInterval] = []
        var i = 0
        while let s = calendar.date(byAdding: unit, value: i, to: start), s < end,
              let e = calendar.date(byAdding: unit, value: i + 1, to: start) {
            result.append(DateInterval(start: s, end: min(e, end)))
            i += 1
        }
        return result
    }
}

struct HistoryDataCap: Equatable, Sendable {
    var used: Int64
    var cap: Int64
    var period: DateInterval

    var fraction: Double { cap > 0 ? Double(used) / Double(cap) : 0 }

    func daysUntilReset(now: Date = Date(), calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: period.end).day ?? 0
    }

    /// The billing period containing `now`, starting at local midnight on `resetDay` (clamped to 1...28).
    static func period(resetDay: Int, now: Date, calendar: Calendar = .current) -> DateInterval {
        var c = calendar.dateComponents([.year, .month], from: now)
        c.day = min(max(resetDay, 1), 28)
        var start = calendar.date(from: c)!
        if start > now { start = calendar.date(byAdding: .month, value: -1, to: start)! }
        return DateInterval(start: start, end: calendar.date(byAdding: .month, value: 1, to: start)!)
    }
}

/// Rolling one-hour upload totals per process, at minute resolution.
struct HistoryUploadWatcher {
    private var minutes: [String: [Int64: Int64]] = [:]
    private var lastAlert: [String: Int64] = [:]

    /// Returns the rolling-hour total when it exceeds `limit` and `process` wasn't alerted in the past hour.
    mutating func add(_ bytes: Int64, process: String, at ts: Int64, limit: Int64) -> Int64? {
        var buckets = minutes[process, default: [:]].filter { $0.key > ts - 3600 }
        buckets[ts / 60 * 60, default: 0] += bytes
        minutes[process] = buckets
        let total = buckets.values.reduce(0, +)
        guard total > limit else { return nil }
        if let last = lastAlert[process], ts - last < 3600 { return nil }
        lastAlert[process] = ts
        return total
    }

    mutating func prune(now ts: Int64) {
        minutes = minutes.compactMapValues { b in
            let kept = b.filter { $0.key > ts - 3600 }
            return kept.isEmpty ? nil : kept
        }
        lastAlert = lastAlert.filter { ts - $0.value < 3600 }
    }
}

enum HistoryText {
    /// shortcut: no public-suffix list, so two-part suffixes (co.uk) are guessed by label length; use a PSL if grouping looks wrong.
    static func domain(of name: String) -> String {
        guard name.contains(where: \.isLetter), !name.contains(":") else { return name }
        let labels = name.split(separator: ".")
        guard labels.count > 2 else { return name }
        let keep = labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3 ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    static func topDomains(_ hosts: [HistoryUsageRow], limit: Int) -> [HistoryUsageRow] {
        var byDomain: [String: HistoryCounts] = [:]
        for h in hosts { byDomain[domain(of: h.name), default: HistoryCounts()].add(down: h.counts.down, up: h.counts.up) }
        return byDomain.map { HistoryUsageRow(name: $0.key, counts: $0.value) }
            .sorted { ($0.counts.total, $1.name) > ($1.counts.total, $0.name) }
            .prefix(limit).map { $0 }
    }

    static func csvField(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
