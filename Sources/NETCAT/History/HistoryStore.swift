import SwiftUI

/// Persists per-minute usage to SQLite and raises data-cap / large-upload alerts.
/// Traffic is buffered in memory and flushed once a minute (and on quit).
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var databaseSizeBytes: Int64 = 0
    /// Bumped when stored data is cleared so open views reload immediately.
    @Published private(set) var dataVersion = 0
    let databaseURL: URL

    static let capWarnedKey = "history.capWarnedPeriod"
    static let capReachedKey = "history.capReachedPeriod"

    private let worker: HistoryWorker
    private let defaults: UserDefaults
    private let notify: (_ id: String, _ title: String, _ body: String) -> Void
    private var pendingUsage: [Int64: HistoryCounts] = [:]
    private var pendingHosts: [HistoryHostKey: HistoryHostCounts] = [:]
    private var uploads = HistoryUploadWatcher()
    private var timers: [Timer] = []
    private var terminateObserver: NSObjectProtocol?

    init(
        databaseURL: URL = URL.applicationSupportDirectory.appending(path: "NETCAT/history.sqlite"),
        defaults: UserDefaults = .standard,
        notify: @escaping (_ id: String, _ title: String, _ body: String) -> Void = { Notifier.send(id: $0, title: $1, body: $2) }
    ) {
        self.databaseURL = databaseURL
        self.defaults = defaults
        self.notify = notify
        worker = HistoryWorker(url: databaseURL)
    }

    func start() {
        guard timers.isEmpty else { return }
        timers = [
            repeating(every: 60) { await $0.flush() },
            repeating(every: 3600) { await $0.prune() },
        ]
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { try? self?.flushSync() }
        }
        Task { await prune() }
    }

    /// Whole-machine bytes since the previous tick (called every second).
    func record(down: UInt64, up: UInt64) {
        guard down > 0 || up > 0 else { return }
        pendingUsage[Self.minute(Date()), default: HistoryCounts()].add(down: Int64(clamping: down), up: Int64(clamping: up))
    }

    /// Per-host/process deltas (called every traffic sample).
    func record(deltas: [TrafficDelta]) {
        let now = Date()
        let ts = Self.minute(now)
        var uploadsByProcess: [String: Int64] = [:]
        for d in deltas where d.bytesIn > 0 || d.bytesOut > 0 {
            let key = HistoryHostKey(ts: ts, host: d.host, process: d.process)
            pendingHosts[key, default: HistoryHostCounts()].counts.add(down: Int64(clamping: d.bytesIn), up: Int64(clamping: d.bytesOut))
            if let name = d.hostName, !name.isEmpty { pendingHosts[key]?.hostName = name }
            uploadsByProcess[d.process, default: 0] += Int64(clamping: d.bytesOut)
        }
        guard pref(Pref.uploadAlertEnabled, true) else { return }
        let limit = Int64(max(0, pref(Pref.uploadAlertMBPerHour, 500.0)) * 1_000_000)
        for (process, bytes) in uploadsByProcess where bytes > 0 {
            guard let total = uploads.add(bytes, process: process, at: Int64(now.timeIntervalSince1970), limit: limit) else { continue }
            notify("history.upload.\(process)", "Large upload from \(process)",
                   "\(process) uploaded \(Fmt.bytes(total)) in the last hour.")
        }
    }

    func clearHistory() {
        pendingUsage = [:]
        pendingHosts = [:]
        uploads = HistoryUploadWatcher()
        defaults.removeObject(forKey: Self.capWarnedKey)
        defaults.removeObject(forKey: Self.capReachedKey)
        worker.submit({ db in
            try db.clear()
            return db.sizeOnDisk
        }, completion: { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                if case .success(let size) = result { self.databaseSizeBytes = size }
                self.dataVersion += 1
            }
        })
    }

    func exportCSV(to url: URL) throws {
        try flushSync()
        try worker.sync { try $0.exportCSV(to: url) }
    }

    /// Totals, chart buckets, top apps/domains and cap status for `range`. Includes not-yet-flushed traffic.
    func summary(for range: HistoryRange, now: Date = Date()) async -> HistorySummary {
        await flush()
        let intervals = range.buckets(now: now)
        let span = DateInterval(start: intervals.first?.start ?? now, end: intervals.last?.end ?? now)
        let capPeriod = capPeriod(now: now)
        let result = await perform { db in
            (
                try intervals.map { HistoryBucket(start: $0.start, end: $0.end, counts: try db.usage(in: $0)) },
                try db.topProcesses(in: span, limit: 5),
                HistoryText.topDomains(try db.hostTotals(in: span), limit: 5),
                try capPeriod.map { try db.usage(in: $0).total }
            )
        }
        guard case .success(let (buckets, apps, domains, capUsed)) = result else {
            return HistorySummary(range: range, buckets: intervals.map { HistoryBucket(start: $0.start, end: $0.end, counts: HistoryCounts()) }, apps: [], domains: [])
        }
        let capTotal = capBytes
        let cap = capUsed.flatMap { used in capPeriod.map { HistoryDataCap(used: used, cap: capTotal, period: $0) } }
        return HistorySummary(range: range, buckets: buckets, apps: apps, domains: domains, cap: cap)
    }

    // MARK: - Flushing

    /// Writes buffered traffic, refreshes the size and checks the data cap.
    func flush() async {
        let usage = pendingUsage, hosts = pendingHosts
        pendingUsage = [:]
        pendingHosts = [:]
        uploads.prune(now: Int64(Date().timeIntervalSince1970))
        let period = capPeriod(now: Date())
        let result = await perform { db in
            try db.add(usage: usage, hosts: hosts)
            return (db.sizeOnDisk, period.flatMap { try? db.usage(in: $0).total })
        }
        switch result {
        case .success(let (size, used)):
            setSize(size)
            if let period, let used { checkDataCap(used: used, period: period) }
        case .failure:
            // The write was rolled back; keep the data for the next attempt.
            for (k, v) in usage { pendingUsage[k, default: HistoryCounts()].add(down: v.down, up: v.up) }
            for (k, v) in hosts {
                pendingHosts[k, default: HistoryHostCounts()].counts.add(down: v.counts.down, up: v.counts.up)
                if let name = v.hostName { pendingHosts[k]?.hostName = name }
            }
        }
    }

    private func flushSync() throws {
        let usage = pendingUsage, hosts = pendingHosts
        pendingUsage = [:]
        pendingHosts = [:]
        try worker.sync { try $0.add(usage: usage, hosts: hosts) }
    }

    func prune() async {
        let days = pref(Pref.retentionDays, 30)
        let cutoff = days > 0 ? Int64(Date().timeIntervalSince1970) - Int64(days) * 86_400 : nil
        if case .success(let size) = await perform({ db in
            if let cutoff { try db.prune(before: cutoff) }
            return db.sizeOnDisk
        }) { setSize(size) }
    }

    private func perform<T>(_ work: @escaping (HistoryDatabase) throws -> T) async -> Result<T, Error> {
        await withCheckedContinuation { continuation in
            worker.submit(work) { continuation.resume(returning: $0) }
        }
    }

    private func setSize(_ size: Int64) {
        if size != databaseSizeBytes { databaseSizeBytes = size }
    }

    // MARK: - Data cap

    private var capBytes: Int64 { Int64(max(0, pref(Pref.dataCapGB, 100.0)) * 1_000_000_000) }

    private func capPeriod(now: Date) -> DateInterval? {
        pref(Pref.dataCapEnabled, false) ? HistoryDataCap.period(resetDay: pref(Pref.dataCapResetDay, 1), now: now) : nil
    }

    private func checkDataCap(used: Int64, period: DateInterval) {
        let cap = HistoryDataCap(used: used, cap: capBytes, period: period)
        guard cap.cap > 0 else { return }
        let key = String(Int64(period.start.timeIntervalSince1970))
        let usedText = "You've used \(Fmt.bytes(used)) of your \(Fmt.bytes(cap.cap)) data cap."
        let reset = period.end.formatted(.dateTime.month(.wide).day())
        if cap.fraction >= 1 {
            guard defaults.string(forKey: Self.capReachedKey) != key else { return }
            defaults.set(key, forKey: Self.capReachedKey)
            defaults.set(key, forKey: Self.capWarnedKey)
            notify("history.cap", "Data cap reached", "\(usedText) It resets on \(reset).")
        } else if cap.fraction >= pref(Pref.dataCapWarnPercent, 80.0) / 100, defaults.string(forKey: Self.capWarnedKey) != key {
            defaults.set(key, forKey: Self.capWarnedKey)
            notify("history.cap", "\(Fmt.percent(cap.fraction)) of data cap used", "\(usedText) It resets on \(reset).")
        }
    }

    // MARK: - Helpers

    private func repeating(every interval: TimeInterval, _ action: @escaping @MainActor (HistoryStore) async -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in if let self { await action(self) } }
        }
        // .common keeps the timer firing while the menu bar panel is tracking events.
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func pref<T>(_ key: String, _ fallback: T) -> T {
        defaults.object(forKey: key) as? T ?? fallback
    }

    static func minute(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970) / 60 * 60
    }
}