import AppKit
import Darwin

/// A row in the "Top apps" card. Icon and display name come from `NSRunningApplication` when the process is a real app.
struct TopApp: Identifiable {
    var name: String
    var icon: NSImage?
    var cpu: Double          // percent of one core
    var rssBytes: UInt64
    var id: String { name }
}

/// Everything read in one background hop. Mach and sysctl calls are cheap; `disk` is only filled when asked.
private struct SystemSample: Sendable {
    var ticks: CPUTicks?
    var memory: MemoryStats?
    var pressure: MemoryPressure?
    var disk: DiskStats?
    var uptime: TimeInterval
}

private enum SystemSampler {
    static func sample(includeDisk: Bool) -> SystemSample {
        SystemSample(ticks: cpuTicks(), memory: memory(), pressure: pressure(), disk: includeDisk ? disk() : nil, uptime: uptime())
    }

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks  // (user, system, idle, nice)
        return CPUTicks(user: t.0, system: t.1, idle: t.2, nice: t.3)
    }

    static func memory() -> MemoryStats? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        var m = MemoryStats(total: ProcessInfo.processInfo.physicalMemory, activePages: UInt64(stats.active_count),
                            wiredPages: UInt64(stats.wire_count), compressedPages: UInt64(stats.compressor_page_count),
                            pageSize: UInt64(getpagesize()))
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            m.swapUsed = swap.xsu_used
            m.swapTotal = swap.xsu_total
        }
        return m
    }

    /// Nil when the sysctl is unreadable (e.g. sandboxed); the UI then hides the chip.
    static func pressure() -> MemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(sysctlLevel: level)
    }

    static func disk() -> DiskStats? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let available = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return DiskStats(total: UInt64(total), available: UInt64(max(0, available)))
    }

    /// Since boot including sleep, unlike `ProcessInfo.systemUptime`.
    static func uptime() -> TimeInterval {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return ProcessInfo.processInfo.systemUptime }
        return Date().timeIntervalSince1970 - Double(boot.tv_sec)
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    static let historyLength = 60

    @Published private(set) var cpu: CPUUsage?
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memory: MemoryStats?
    @Published private(set) var pressure: MemoryPressure?
    @Published private(set) var disk: DiskStats?
    @Published private(set) var uptime: TimeInterval = 0
    @Published private(set) var thermal = ProcessInfo.processInfo.thermalState
    @Published private(set) var topCPU: [TopApp] = []
    @Published private(set) var topMemory: [TopApp] = []
    @Published private(set) var scan = FolderScanState()
    @Published private(set) var temps: TempReading?
    @Published private(set) var tempHistory: [Double] = []
    private var hotSince: Date?
    private var lastTempAlert = Date.distantPast

    private var loop: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var scanID = UUID()
    private var previousTicks: CPUTicks?
    private var lastDiskRead = Date.distantPast

    init() {}

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var interval: Double? = 1  // a quick second sample so the CPU reading appears right away
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                await self.wait(fixed: interval)
                interval = nil
            }
        }
    }

    // MARK: Sampling

    /// Sleeps `fixed` seconds (or the live poll interval), but wakes early when the panel opens so it never shows stale numbers.
    private func wait(fixed: Double?) async {
        let began = Date()
        let wasVisible = AppModel.shared.isPanelVisible
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(400))
            let visible = AppModel.shared.isPanelVisible
            if (visible && !wasVisible) || Date().timeIntervalSince(began) >= (fixed ?? AppModel.shared.pollInterval) { return }
        }
    }

    private func tick() async {
        let wantDisk = Date().timeIntervalSince(lastDiskRead) > 20
        if wantDisk { lastDiskRead = Date() }
        let s = await Task.detached(priority: .utility) { SystemSampler.sample(includeDisk: wantDisk) }.value

        if let ticks = s.ticks {
            if let prev = previousTicks, let usage = CPUUsage.between(prev, ticks) {
                cpu = usage
                cpuHistory.append(usage.total)
                if cpuHistory.count > Self.historyLength { cpuHistory.removeFirst(cpuHistory.count - Self.historyLength) }
            }
            previousTicks = ticks
        }
        if let m = s.memory, m != memory { memory = m }
        if s.pressure != pressure { pressure = s.pressure }
        if let d = s.disk, d != disk { disk = d }
        uptime = s.uptime
        let state = ProcessInfo.processInfo.thermalState
        if state != thermal { thermal = state }

        // A full sensor sweep costs ~45 ms; skip it while nothing shows or watches temperatures.
        let d = UserDefaults.standard
        if AppModel.shared.isPanelVisible || d.bool(forKey: Pref.menuBarTemp) || d.bool(forKey: Pref.tempAlertEnabled) {
            let reading = await Task.detached(priority: .utility) { TemperatureReader.shared.read() }.value
            if reading != temps { temps = reading }
            if let hot = reading.cpuHot {
                tempHistory.append(hot)
                if tempHistory.count > Self.historyLength { tempHistory.removeFirst(tempHistory.count - Self.historyLength) }
                checkTempAlert(hot)
            }
        }

        if AppModel.shared.isPanelVisible { await refreshTopApps() }
    }

    /// Alerts once the CPU has stayed above the threshold for a minute; at most every 10 minutes.
    private func checkTempAlert(_ celsius: Double) {
        let d = UserDefaults.standard
        guard d.bool(forKey: Pref.tempAlertEnabled), celsius >= d.double(forKey: Pref.tempAlertC) else { hotSince = nil; return }
        let now = Date()
        let since = hotSince ?? now
        hotSince = since
        guard now.timeIntervalSince(since) >= 60, now.timeIntervalSince(lastTempAlert) >= 600 else { return }
        lastTempAlert = now
        Notifier.send(id: "netcat.temp", title: "Your Mac is running hot",
                      body: "CPU has been at \(Fmt.temp(celsius)) for over a minute. Check System for apps using a lot of CPU.")
    }

    private func refreshTopApps() async {
        let output = await Shell.run("/bin/ps", ["-Aceo", "pid=,pcpu=,rss=,comm="], timeout: 10)
        let processes = SystemParse.ps(output)
        guard !processes.isEmpty else { return }
        topCPU = SystemParse.top(processes, by: \.cpu).map(Self.resolve)
        topMemory = SystemParse.top(processes, by: { Double($0.rssBytes) }).map(Self.resolve)
    }

    private static func resolve(_ usage: AppUsage) -> TopApp {
        let app = usage.pids.lazy.compactMap { NSRunningApplication(processIdentifier: $0) }.first { $0.localizedName != nil }
        return TopApp(name: app?.localizedName ?? usage.name, icon: app?.icon, cpu: usage.cpu, rssBytes: usage.rssBytes)
    }

    // MARK: Folder sizes (on demand)

    func scanFolders() {
        guard !scan.isScanning else { return }
        let targets = FolderScan.targets(home: FileManager.default.homeDirectoryForCurrentUser)
        let id = UUID()
        scanID = id
        scan = FolderScanState(total: targets.count, isScanning: true, hasRun: true)
        scanTask = Task { [weak self] in
            await withTaskGroup(of: FolderSize?.self) { group in
                var pending = targets.makeIterator()
                for _ in 0..<4 {
                    guard let url = pending.next() else { break }
                    group.addTask { await FolderScan.size(of: url) }
                }
                while let result = await group.next() {
                    self?.record(result, scan: id)
                    if !Task.isCancelled, let url = pending.next() {
                        group.addTask { await FolderScan.size(of: url) }
                    }
                }
            }
            self?.finishScan(id)
        }
    }

    func cancelScan() {
        guard scan.isScanning else { return }
        scanTask?.cancel()
        scan.isScanning = false
        scan.wasCancelled = true
    }

    private func record(_ item: FolderSize?, scan id: UUID) {
        guard id == scanID, scan.isScanning else { return }  // late result from a cancelled scan
        scan.done += 1
        if let item { FolderScan.insert(item, into: &scan.items) }
    }

    private func finishScan(_ id: UUID) { if id == scanID { scan.isScanning = false } }
}
