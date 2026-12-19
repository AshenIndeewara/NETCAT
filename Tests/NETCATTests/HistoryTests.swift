import XCTest
@testable import NETCAT

final class HistoryTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "netcat-history-tests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    // MARK: Database

    func testUpsertAddsToExistingRowsAndPrunes() throws {
        let db = try HistoryDatabase(url: dir.appending(path: "nested/h.sqlite"))
        let key = HistoryHostKey(ts: 120, host: "1.2.3.4", process: "curl")
        try db.add(usage: [60: HistoryCounts(down: 10, up: 1)], hosts: [key: HistoryHostCounts(hostName: nil, counts: HistoryCounts(down: 5, up: 2))])
        try db.add(usage: [60: HistoryCounts(down: 5, up: 1), 600: HistoryCounts(down: 100, up: 0)],
                   hosts: [key: HistoryHostCounts(hostName: "a.example.com", counts: HistoryCounts(down: 1, up: 1))])

        let all = DateInterval(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600))
        XCTAssertEqual(try db.usage(in: all), HistoryCounts(down: 115, up: 2))
        XCTAssertEqual(try db.hostTotals(in: all), [HistoryUsageRow(name: "a.example.com", counts: HistoryCounts(down: 6, up: 3))])
        XCTAssertEqual(try db.topProcesses(in: all, limit: 5).map(\.name), ["curl"])

        try db.prune(before: 300)
        XCTAssertEqual(try db.usage(in: all), HistoryCounts(down: 100, up: 0))
        XCTAssertTrue(try db.hostTotals(in: all).isEmpty)
        XCTAssertGreaterThan(db.sizeOnDisk, 0)
    }

    func testExportCSVEscapesFields() throws {
        let db = try HistoryDatabase(url: dir.appending(path: "h.sqlite"))
        try db.add(usage: [0: HistoryCounts(down: 7, up: 3)],
                   hosts: [HistoryHostKey(ts: 0, host: "::1", process: "My \"App\", Inc"): HistoryHostCounts(hostName: nil, counts: HistoryCounts(down: 2, up: 1))])
        let out = dir.appending(path: "out.csv")
        try db.exportCSV(to: out)
        let lines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, [
            "timestamp,type,host,host_name,process,bytes_in,bytes_out",
            "1970-01-01T00:00:00Z,total,,,,7,3",
            "1970-01-01T00:00:00Z,host,::1,,\"My \"\"App\"\", Inc\",2,1",
        ])
    }

    // MARK: Pure logic

    func testRangeBuckets() {
        let now = date("2026-12-20T15:30:00Z")
        let today = HistoryRange.today.buckets(now: now, calendar: utc)
        XCTAssertEqual(today.count, 24)
        XCTAssertEqual(today.first?.start, date("2026-12-20T00:00:00Z"))
        XCTAssertEqual(HistoryRange.week.buckets(now: now, calendar: utc).first?.start, date("2026-12-14T00:00:00Z"))
        XCTAssertEqual(HistoryRange.month.buckets(now: now, calendar: utc).count, 30)
        let year = HistoryRange.year.buckets(now: now, calendar: utc)
        XCTAssertEqual(year.count, 12)
        XCTAssertEqual(year.first?.start, date("2026-01-01T00:00:00Z"))
        XCTAssertEqual(year.last?.end, date("2027-01-01T00:00:00Z"))
        XCTAssertTrue(zip(year, year.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    func testDataCapPeriod() {
        let after = HistoryDataCap.period(resetDay: 15, now: date("2026-12-20T10:00:00Z"), calendar: utc)
        XCTAssertEqual(after, DateInterval(start: date("2026-12-15T00:00:00Z"), end: date("2027-01-15T00:00:00Z")))
        let before = HistoryDataCap.period(resetDay: 15, now: date("2026-12-10T10:00:00Z"), calendar: utc)
        XCTAssertEqual(before.start, date("2026-11-15T00:00:00Z"))
        let cap = HistoryDataCap(used: 0, cap: 1, period: after)
        XCTAssertEqual(cap.daysUntilReset(now: date("2026-12-20T23:00:00Z"), calendar: utc), 26)
    }

    func testUploadWatcherAlertsOncePerHour() {
        var w = HistoryUploadWatcher()
        XCTAssertNil(w.add(60, process: "a", at: 0, limit: 100))
        XCTAssertEqual(w.add(60, process: "a", at: 30, limit: 100), 120)
        XCTAssertNil(w.add(500, process: "a", at: 600, limit: 100), "already alerted this hour")
        XCTAssertNil(w.add(500, process: "b", at: 600, limit: 1000), "per-process totals")
        XCTAssertEqual(w.add(200, process: "a", at: 3630, limit: 100), 700, "old minutes roll off, alert again after an hour")
    }

    func testDomainGrouping() {
        XCTAssertEqual(HistoryText.domain(of: "lb-140-82-112-3-iad.github.com"), "github.com")
        XCTAssertEqual(HistoryText.domain(of: "www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(HistoryText.domain(of: "17.253.144.10"), "17.253.144.10")
        XCTAssertEqual(HistoryText.domain(of: "2606:4700::1"), "2606:4700::1")
        let top = HistoryText.topDomains([
            HistoryUsageRow(name: "a.github.com", counts: HistoryCounts(down: 5, up: 0)),
            HistoryUsageRow(name: "b.github.com", counts: HistoryCounts(down: 5, up: 0)),
            HistoryUsageRow(name: "apple.com", counts: HistoryCounts(down: 8, up: 0)),
        ], limit: 5)
        XCTAssertEqual(top.map(\.name), ["github.com", "apple.com"])
    }

    // MARK: Store

    @MainActor
    func testStoreSummaryAlertsAndClear() async throws {
        let suite = "netcat-history-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: Pref.dataCapEnabled)
        defaults.set(0.000_001, forKey: Pref.dataCapGB) // 1000 bytes
        defaults.set(80.0, forKey: Pref.dataCapWarnPercent)
        defaults.set(1.0, forKey: Pref.uploadAlertMBPerHour)

        var sent: [String] = []
        let store = HistoryStore(databaseURL: dir.appending(path: "h.sqlite"), defaults: defaults) { id, _, _ in sent.append(id) }

        store.record(down: 850, up: 0)
        store.record(deltas: [TrafficDelta(host: "1.1.1.1", hostName: "edge.example.com", process: "rsync", bytesIn: 10, bytesOut: 2_000_000)])
        store.record(deltas: [TrafficDelta(host: "1.1.1.1", hostName: nil, process: "rsync", bytesIn: 0, bytesOut: 2_000_000)])
        XCTAssertEqual(sent, ["history.upload.rsync"])

        let summary = await store.summary(for: .today)
        XCTAssertEqual(summary.totals, HistoryCounts(down: 850, up: 0))
        XCTAssertEqual(summary.apps.first?.name, "rsync")
        XCTAssertEqual(summary.apps.first?.counts.up, 4_000_000)
        XCTAssertEqual(summary.domains.first?.name, "example.com")
        XCTAssertEqual(summary.cap?.used, 850)
        XCTAssertEqual(sent.filter { $0 == "history.cap" }.count, 1, "warned at 80%")
        XCTAssertGreaterThan(store.databaseSizeBytes, 0)

        await store.flush()
        XCTAssertEqual(sent.filter { $0 == "history.cap" }.count, 1, "no repeat warning in the same period")
        store.record(down: 200, up: 0)
        await store.flush()
        XCTAssertEqual(sent.filter { $0 == "history.cap" }.count, 2, "cap reached")

        store.clearHistory()
        XCTAssertNil(defaults.string(forKey: HistoryStore.capWarnedKey))
        let cleared = await store.summary(for: .today)
        XCTAssertEqual(cleared.totals.total, 0)
        XCTAssertTrue(cleared.apps.isEmpty)

        let csv = dir.appending(path: "export.csv")
        try store.exportCSV(to: csv)
        XCTAssertEqual(try String(contentsOf: csv, encoding: .utf8), "timestamp,type,host,host_name,process,bytes_in,bytes_out\n")
    }
}
