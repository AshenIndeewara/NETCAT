import XCTest
@testable import NETCAT

final class SystemTests: XCTestCase {
    func testCPUUsageDelta() throws {
        let a = CPUTicks(user: 100, system: 50, idle: 800, nice: 50)
        let b = CPUTicks(user: 160, system: 70, idle: 860, nice: 50)  // +60 user, +20 system, +60 idle
        let u = try XCTUnwrap(CPUUsage.between(a, b))
        XCTAssertEqual(u.total, 80.0 / 140.0, accuracy: 1e-9)
        XCTAssertEqual(u.user, 60.0 / 140.0, accuracy: 1e-9)
        XCTAssertEqual(u.system, 20.0 / 140.0, accuracy: 1e-9)
        XCTAssertNil(CPUUsage.between(a, a))
    }

    func testCPUTicksWrap() throws {
        let a = CPUTicks(user: .max - 9, system: 0, idle: 0, nice: 0)
        let b = CPUTicks(user: 10, system: 0, idle: 20, nice: 0)  // user wrapped: +20
        XCTAssertEqual(try XCTUnwrap(CPUUsage.between(a, b)).total, 0.5, accuracy: 1e-9)
    }

    func testMemoryBreakdown() {
        let m = MemoryStats(total: 16_000, activePages: 4, wiredPages: 2, compressedPages: 1, pageSize: 1000)
        XCTAssertEqual(m.used, 7000)
        XCTAssertEqual(m.free, 9000)
        XCTAssertEqual(m.usedFraction, 7.0 / 16.0, accuracy: 1e-9)
        let s = m.segments
        XCTAssertEqual(s.app + s.wired + s.compressed + s.free, 1, accuracy: 1e-9)
        // used beyond total (race between sysctl and mach reads) must not break the bar
        let over = MemoryStats(total: 1000, activePages: 2, wiredPages: 0, compressedPages: 0, pageSize: 1000)
        XCTAssertEqual(over.free, 0)
        XCTAssertEqual(over.usedFraction, 1)
    }

    func testPressureLevels() {
        XCTAssertEqual(MemoryPressure(sysctlLevel: 1), .normal)
        XCTAssertEqual(MemoryPressure(sysctlLevel: 2), .warning)
        XCTAssertEqual(MemoryPressure(sysctlLevel: 4), .critical)
        XCTAssertNil(MemoryPressure(sysctlLevel: 3))
    }

    func testDiskAndLevels() {
        let d = DiskStats(total: 1000, available: 250)
        XCTAssertEqual(d.used, 750)
        XCTAssertEqual(d.usedFraction, 0.75, accuracy: 1e-9)
        XCTAssertEqual(UsageLevel.of(0.5, warn: 0.7, critical: 0.9), .normal)
        XCTAssertEqual(UsageLevel.of(0.7, warn: 0.7, critical: 0.9), .warning)
        XCTAssertEqual(UsageLevel.of(0.95, warn: 0.7, critical: 0.9), .critical)
    }

    func testPSParseHandlesSpacesAndJunk() {
        let out = """
          1   0.0  1234 launchd
         42  12.5 204800 Google Chrome Helper
        bad line
         77   3,5   900 WindowServer
        """
        let p = SystemParse.ps(out)
        XCTAssertEqual(p.map(\.pid), [1, 42, 77])
        XCTAssertEqual(p[1].command, "Google Chrome Helper")
        XCTAssertEqual(p[1].cpu, 12.5)
        XCTAssertEqual(p[1].rssKB, 204_800)
        XCTAssertEqual(p[2].cpu, 3.5)
    }

    func testTopGroupsAndSorts() {
        let procs = [
            PSProcess(pid: 1, cpu: 10, rssKB: 100, command: "Helper"),
            PSProcess(pid: 2, cpu: 15, rssKB: 100, command: "Helper"),
            PSProcess(pid: 3, cpu: 20, rssKB: 50, command: "Solo"),
            PSProcess(pid: 4, cpu: 99, rssKB: 1, command: "ps"),
            PSProcess(pid: 5, cpu: 1, rssKB: 500, command: "Big"),
        ]
        let byCPU = SystemParse.top(procs, count: 2, by: \.cpu)
        XCTAssertEqual(byCPU.map(\.name), ["Helper", "Solo"])
        XCTAssertEqual(byCPU[0].pids, [1, 2])
        XCTAssertEqual(byCPU[0].rssBytes, 200 * 1024)
        XCTAssertEqual(SystemParse.top(procs, by: { Double($0.rssBytes) }).first?.name, "Big")
    }

    func testDuParseAndFormats() {
        XCTAssertEqual(SystemParse.duBytes("2048\t/Users/x/Movies\n"), 2048 * 1024)
        XCTAssertNil(SystemParse.duBytes("du: nope"))
        XCTAssertEqual(SystemParse.uptime(59), "0m")
        XCTAssertEqual(SystemParse.uptime(3 * 3600 + 5 * 60), "3h 5m")
        XCTAssertEqual(SystemParse.uptime(2 * 86_400 + 4 * 3600), "2d 4h")
        XCTAssertEqual(SystemParse.memory(16 * 1_073_741_824), "16 GB")
    }

    func testFolderTargetsAndInsertOrder() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("netcat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["Documents", ".cache", "Library"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertEqual(FolderScan.targets(home: home).map(\.lastPathComponent), ["Documents", "Library"])

        var items: [FolderSize] = []
        for (n, b) in [("a", 5), ("b", 50), ("c", 20)] as [(String, UInt64)] {
            FolderScan.insert(FolderSize(url: home.appendingPathComponent(n), bytes: b), into: &items)
        }
        XCTAssertEqual(items.map(\.name), ["b", "c", "a"])
    }

    func testFolderSizeRunsDu() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("netcat-du-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(count: 300_000).write(to: dir.appendingPathComponent("f"))
        let size = await FolderScan.size(of: dir)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(size).bytes, 300_000)
    }
}
