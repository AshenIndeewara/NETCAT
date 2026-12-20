import Foundation
import IOKit

struct TempSensor: Equatable, Identifiable {
    var id: String { name }
    var name: String
    var celsius: Double
}

enum TempGroup: String, CaseIterable, Identifiable {
    case cpuPerformance, cpuEfficiency, chip, gpu, media, ssd, battery, board
    var id: String { rawValue }

    var label: String {
        switch self {
        case .cpuPerformance: "CPU performance cores"
        case .cpuEfficiency: "CPU efficiency cores"
        case .chip: "Chip"
        case .gpu: "GPU"
        case .media: "Neural Engine & media"
        case .ssd: "SSD"
        case .battery: "Battery"
        case .board: "Board"
        }
    }

    var icon: String {
        switch self {
        case .cpuPerformance: "bolt.fill"
        case .cpuEfficiency: "leaf.fill"
        case .chip: "cpu"
        case .gpu: "square.3.layers.3d"
        case .media: "brain"
        case .ssd: "internaldrive"
        case .battery: "battery.75percent"
        case .board: "rectangle.connected.to.line.below"
        }
    }

    /// Apple Silicon sensor names (M1–M4): "pACC MTR Temp Sensor2", "GPU MTR Temp Sensor1", "NAND CH0 temp", ….
    static func of(_ name: String) -> TempGroup {
        let n = name.lowercased()
        if n.hasPrefix("pacc") { return .cpuPerformance }
        if n.hasPrefix("eacc") { return .cpuEfficiency }
        if n.hasPrefix("gpu") { return .gpu }
        if n.hasPrefix("ane") || n.hasPrefix("isp") || n.hasPrefix("ave") { return .media }
        if n.contains("nand") { return .ssd }
        if n.contains("battery") { return .battery }
        if n.contains("tdev") { return .board }
        return .chip
    }
}

struct GroupStat: Equatable {
    var average: Double
    var max: Double
}

struct FanReading: Equatable, Identifiable {
    var id: Int
    var rpm: Double
    var maxRPM: Double?
}

struct TempReading: Equatable {
    var sensors: [TempSensor] = []
    var fans: [FanReading] = []

    var groups: [(group: TempGroup, stat: GroupStat)] {
        TempGroup.allCases.compactMap { g in
            let v = sensors.filter { TempGroup.of($0.name) == g }.map(\.celsius)
            guard let mx = v.max() else { return nil }
            return (g, GroupStat(average: v.reduce(0, +) / Double(v.count), max: mx))
        }
    }

    /// Hottest CPU core; chips without per-cluster sensors fall back to the die sensors.
    var cpuHot: Double? {
        let cpu = sensors.filter { [.cpuPerformance, .cpuEfficiency].contains(TempGroup.of($0.name)) }
        return (cpu.isEmpty ? sensors.filter { TempGroup.of($0.name) == .chip } : cpu).map(\.celsius).max()
    }

    /// Drops channels that aren't wired up: negative readings, absurd values, and the 30.0 °C placeholder idle blocks report.
    static func plausible(_ c: Double) -> Bool { c > 0 && c < 130 && c != 30.0 }
}

/// Reads Apple Silicon temperature sensors through the IOHIDEventSystem (no root needed). These calls are
/// private IOKit API, so they're looked up at runtime and the feature quietly reports nothing if they vanish.
final class TemperatureReader: @unchecked Sendable {
    static let shared = TemperatureReader()

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias MatchFn = @convention(c) (AnyObject, CFDictionary) -> Void
    private typealias ServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias PropFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias EventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias FloatFn = @convention(c) (AnyObject, UInt32) -> Double

    private let lock = NSLock()
    private var services: [(name: String, service: AnyObject)] = []
    private var copyEvent: EventFn?
    private var floatValue: FloatFn?
    private let smc = SMC()

    private init() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let c = dlsym(h, "IOHIDEventSystemClientCreate"), let m = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let s = dlsym(h, "IOHIDEventSystemClientCopyServices"), let p = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let e = dlsym(h, "IOHIDServiceClientCopyEvent"), let f = dlsym(h, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(c, to: CreateFn.self)(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        // Usage page 0xFF00 / usage 5: Apple vendor temperature sensors.
        unsafeBitCast(m, to: MatchFn.self)(client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary)
        let list = (unsafeBitCast(s, to: ServicesFn.self)(client)?.takeRetainedValue() as? [AnyObject]) ?? []
        let prop = unsafeBitCast(p, to: PropFn.self)
        services = list.map { ((prop($0, "Product" as CFString)?.takeRetainedValue() as? String) ?? "Sensor", $0) }
        copyEvent = unsafeBitCast(e, to: EventFn.self)
        floatValue = unsafeBitCast(f, to: FloatFn.self)
        clientRef = client
    }

    private var clientRef: AnyObject?

    func read() -> TempReading {
        lock.withLock {
            var sensors: [TempSensor] = []
            var seen: [String: Int] = [:]
            if let copyEvent, let floatValue {
                let temperatureEvent: Int64 = 15
                for (name, service) in services {
                    guard let event = copyEvent(service, temperatureEvent, 0, 0)?.takeRetainedValue() else { continue }
                    let c = floatValue(event, UInt32(temperatureEvent) << 16)
                    guard TempReading.plausible(c) else { continue }
                    seen[name, default: 0] += 1
                    sensors.append(TempSensor(name: seen[name]! > 1 ? "\(name) \(seen[name]!)" : name, celsius: c))
                }
            }
            return TempReading(sensors: sensors.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                               fans: smc.fans())
        }
    }
}

/// Fan speeds from the System Management Controller. Fanless Macs (MacBook Air) report zero fans.
final class SMC {
    private var conn: io_connect_t = 0

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &conn) != KERN_SUCCESS { conn = 0 }
    }

    deinit { if conn != 0 { IOServiceClose(conn) } }

    func fans() -> [FanReading] {
        guard let count = read("FNum").flatMap(SMC.decode), count >= 1 else { return [] }
        return (0..<min(Int(count), 8)).compactMap { i in
            guard let rpm = read("F\(i)Ac").flatMap(SMC.decode) else { return nil }
            return FanReading(id: i, rpm: rpm, maxRPM: read("F\(i)Mx").flatMap(SMC.decode))
        }
    }

    /// Raw value and 4-char type for a key, via the AppleSMC user client (80-byte SMCKeyData struct, selector 2).
    func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard conn != 0, let k = SMC.fourCC(key) else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        SMC.put(k, into: &input, at: 0)
        input[42] = 9 // kSMCGetKeyInfo
        guard let info = call(input) else { return nil }
        let size = Int(info.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self) })
        let type = info.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 32, as: UInt32.self) }
        guard (1...32).contains(size) else { return nil }
        input[28..<32] = withUnsafeBytes(of: UInt32(size).littleEndian) { ArraySlice($0) }
        input[42] = 5 // kSMCReadKey
        guard let out = call(input) else { return nil }
        return (SMC.string(type), Array(out[48..<48 + size]))
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: 80)
        var outSize = 80
        let kr = input.withUnsafeBytes { inp in
            output.withUnsafeMutableBytes { out in
                IOConnectCallStructMethod(conn, 2, inp.baseAddress, 80, out.baseAddress, &outSize)
            }
        }
        return kr == KERN_SUCCESS && output[40] == 0 ? output : nil // byte 40: SMC result code
    }

    static func decode(_ v: (type: String, bytes: [UInt8])) -> Double? {
        let b = v.bytes
        switch v.type {
        case "flt " where b.count == 4: return Double(Float(bitPattern: UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24))
        case "fpe2" where b.count == 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4
        case "ui8 " where b.count >= 1: return Double(b[0])
        case "ui16" where b.count == 2: return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case "ui32" where b.count == 4: return Double(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        default: return nil
        }
    }

    static func fourCC(_ s: String) -> UInt32? {
        let u = Array(s.utf8)
        guard u.count == 4 else { return nil }
        return u.reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func string(_ v: UInt32) -> String {
        String(decoding: [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)], as: UTF8.self)
    }

    private static func put(_ v: UInt32, into buf: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: v.littleEndian) { buf.replaceSubrange(offset..<offset + 4, with: $0) }
    }
}
