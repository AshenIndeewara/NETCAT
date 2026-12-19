import Foundation

// Pure value types, parsers and math for the System tab. No UI, no I/O: everything here is unit-tested.

/// Cumulative CPU ticks from `host_statistics(HOST_CPU_LOAD_INFO)`. The kernel counters are 32-bit and wrap.
struct CPUTicks: Equatable, Sendable {
    var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
}

/// Fractions 0...1 of all-core capacity.
struct CPUUsage: Equatable, Sendable {
    var total: Double, user: Double, system: Double

    static func between(_ a: CPUTicks, _ b: CPUTicks) -> CPUUsage? {
        let user = Double(b.user &- a.user), system = Double(b.system &- a.system)
        let idle = Double(b.idle &- a.idle), nice = Double(b.nice &- a.nice)
        let sum = user + system + idle + nice
        guard sum > 0 else { return nil }
        return CPUUsage(total: (user + system + nice) / sum, user: (user + nice) / sum, system: system / sum)
    }
}

struct MemoryStats: Equatable, Sendable {
    var total: UInt64
    var app: UInt64
    var wired: UInt64
    var compressed: UInt64
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0

    /// Pages come straight from `vm_statistics64`; used = active + wired + compressed.
    init(total: UInt64, activePages: UInt64, wiredPages: UInt64, compressedPages: UInt64, pageSize: UInt64) {
        self.total = total
        app = activePages * pageSize
        wired = wiredPages * pageSize
        compressed = compressedPages * pageSize
    }

    var used: UInt64 { app + wired + compressed }
    var free: UInt64 { total > used ? total - used : 0 }
    var usedFraction: Double { total == 0 ? 0 : min(1, Double(used) / Double(total)) }

    /// Segment fractions of the total (app, wired, compressed, free) that always sum to 1.
    var segments: (app: Double, wired: Double, compressed: Double, free: Double) {
        let denominator = Double(max(total, used))
        guard denominator > 0 else { return (0, 0, 0, 1) }
        return (Double(app) / denominator, Double(wired) / denominator, Double(compressed) / denominator, Double(free) / denominator)
    }
}

enum MemoryPressure: Equatable, Sendable {
    case normal, warning, critical

    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
    init?(sysctlLevel: Int32) {
        switch sysctlLevel {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

struct DiskStats: Equatable, Sendable {
    var total: UInt64
    var available: UInt64
    var used: UInt64 { total > available ? total - available : 0 }
    var usedFraction: Double { total == 0 ? 0 : min(1, Double(used) / Double(total)) }
}

enum UsageLevel: Equatable {
    case normal, warning, critical

    static func of(_ fraction: Double, warn: Double, critical: Double) -> UsageLevel {
        fraction >= critical ? .critical : fraction >= warn ? .warning : .normal
    }
}

/// One process line from `ps`.
struct PSProcess: Equatable, Sendable {
    var pid: Int32
    var cpu: Double      // percent of one core
    var rssKB: UInt64
    var command: String
}

/// Processes sharing a name (e.g. every "Google Chrome Helper") merged into one row.
struct AppUsage: Equatable, Sendable {
    var name: String
    var pids: [Int32]
    var cpu: Double
    var rssBytes: UInt64
}

enum SystemParse {
    /// Parses `ps -Aceo pid=,pcpu=,rss=,comm=`. The command may contain spaces, so only the first three columns are split.
    static func ps(_ output: String) -> [PSProcess] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 4, let pid = Int32(parts[0]),
                  let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")),
                  let rss = UInt64(parts[2]) else { return nil }
            let command = parts[3].trimmingCharacters(in: .whitespaces)
            return command.isEmpty ? nil : PSProcess(pid: pid, cpu: cpu, rssKB: rss, command: command)
        }
    }

    /// Merges same-named processes and returns the `count` largest by `key`. `ps` itself is skipped: it always looks busy for a moment.
    static func top(_ processes: [PSProcess], count: Int = 5, by key: (AppUsage) -> Double) -> [AppUsage] {
        var groups: [String: AppUsage] = [:]
        for p in processes where p.command != "ps" {
            var g = groups[p.command] ?? AppUsage(name: p.command, pids: [], cpu: 0, rssBytes: 0)
            g.pids.append(p.pid)
            g.cpu += p.cpu
            g.rssBytes += p.rssKB * 1024
            groups[p.command] = g
        }
        return Array(groups.values.sorted { (key($0), $1.name) > (key($1), $0.name) }.prefix(count))
    }

    /// `du -sk` prints "<kilobytes>\t<path>".
    static func duBytes(_ output: String) -> UInt64? {
        guard let first = output.split(whereSeparator: \.isWhitespace).first, let kb = UInt64(first) else { return nil }
        return kb * 1024
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        let (d, h, m) = (s / 86_400, s % 86_400 / 3600, s % 3600 / 60)
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    /// Binary units (16 GB RAM reads "16 GB", as in Activity Monitor), unlike `Fmt.bytes` which is decimal like Finder.
    static func memory(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
}

struct FolderSize: Identifiable, Equatable, Sendable {
    var url: URL
    var bytes: UInt64
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var isDirectory: Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? true }
}

struct FolderScanState: Equatable {
    var items: [FolderSize] = []
    var done = 0
    var total = 0
    var isScanning = false
    var wasCancelled = false
    var hasRun = false
    var totalBytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
}

private final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
}

enum FolderScan {
    /// Non-hidden children of `home` plus `~/Library` (hidden from Finder, but usually the biggest), without duplicates.
    static func targets(home: URL) -> [URL] {
        var urls = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let library = home.appendingPathComponent("Library")
        if FileManager.default.fileExists(atPath: library.path), !urls.contains(where: { $0.lastPathComponent == "Library" }) {
            urls.append(library)
        }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Inserts keeping the list sorted largest-first.
    static func insert(_ item: FolderSize, into items: inout [FolderSize]) {
        let index = items.firstIndex { $0.bytes < item.bytes } ?? items.endIndex
        items.insert(item, at: index)
    }

    /// `du -sk -x` for one path. Returns nil when cancelled or `du` could not run. The process is terminated on cancellation.
    static func size(of url: URL) async -> FolderSize? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", "-x", url.path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice  // permission-denied noise
        let box = ProcessBox(process)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled else { return cont.resume() }
                process.terminationHandler = { _ in cont.resume() }
                do { try process.run() } catch { cont.resume() }
            }
        } onCancel: {
            if box.process.isRunning { box.process.terminate() }
        }
        guard !Task.isCancelled else { return nil }
        // Output is one short line, far below the pipe buffer, so reading after exit cannot deadlock.
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return SystemParse.duBytes(text).map { FolderSize(url: url, bytes: $0) }
    }
}
