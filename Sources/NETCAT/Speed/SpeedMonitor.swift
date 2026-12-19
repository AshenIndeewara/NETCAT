import Foundation

/// Whole-machine throughput from interface byte counters, sampled every second.
@MainActor
final class SpeedMonitor: ObservableObject {
    @Published private(set) var downRate: Double = 0   // bytes/s
    @Published private(set) var upRate: Double = 0
    @Published private(set) var sessionDown: UInt64 = 0
    @Published private(set) var sessionUp: UInt64 = 0
    @Published private(set) var downHistory: [Double] = Array(repeating: 0, count: 60)
    @Published private(set) var upHistory: [Double] = Array(repeating: 0, count: 60)

    /// Called each second with bytes received/sent since the previous tick.
    var onTick: ((_ down: UInt64, _ up: UInt64) -> Void)?

    private var last: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        last = Self.readCounters()
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    private func tick() {
        let now = Self.readCounters()
        var down: UInt64 = 0, up: UInt64 = 0
        for (name, c) in now {
            guard let p = last[name] else { continue }
            // if_data counters are 32-bit; wrapping subtraction survives one rollover per second.
            down += UInt64(c.rx &- p.rx)
            up += UInt64(c.tx &- p.tx)
        }
        last = now
        downRate = Double(down)
        upRate = Double(up)
        sessionDown += down
        sessionUp += up
        downHistory = Array((downHistory + [downRate]).suffix(60))
        upHistory = Array((upHistory + [upRate]).suffix(60))
        onTick?(down, up)
    }

    /// Physical interfaces only (Wi-Fi/Ethernet/cellular tether), so VPN tunnels aren't double counted.
    nonisolated static func readCounters() -> [String: (rx: UInt32, tx: UInt32)] {
        var result: [String: (rx: UInt32, tx: UInt32)] = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return result }
        defer { freeifaddrs(head) }
        var cur = head
        while let ifa = cur?.pointee {
            defer { cur = ifa.ifa_next }
            let name = String(cString: ifa.ifa_name)
            guard ifa.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
                  name.hasPrefix("en") || name.hasPrefix("pdp_ip"),
                  let data = ifa.ifa_data?.assumingMemoryBound(to: if_data.self).pointee else { continue }
            result[name] = (data.ifi_ibytes, data.ifi_obytes)
        }
        return result
    }
}
