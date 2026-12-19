import AppKit
import Darwin

/// Samples nettop and keeps per-host and per-app session totals.
@MainActor
final class TrafficMonitor: ObservableObject {
    /// Called once per sample (after the baseline) with per-host, per-process byte deltas.
    var onDeltas: (([TrafficDelta]) -> Void)?

    @Published private(set) var session = TrafficSession()
    @Published private(set) var hasBaseline = false
    @Published private(set) var lastSample: Date?
    @Published private(set) var sniffStatus = SniffStatus.off

    enum SniffStatus: Equatable {
        case off, needsHelper, running(String), failed(String)
    }

    /// Hosts that moved data within this many seconds count as active.
    static let activeWindow: TimeInterval = 30

    private var tracker = ConnectionDeltaTracker()
    private var task: Task<Void, Never>?
    private var identities: [String: AppIdentity] = [:]
    private var names: [String: String] = [:]
    private var lookedUp: Set<String> = []
    private var owners: [String: String] = [:]
    private var ownerLookedUp: Set<String> = []
    private var domains: [String: String] = [:]
    private var icons: [String: NSImage] = [:]
    private var sniffer: SNISniffer?
    private var samplesSinceSniffCheck = sniffCheckEvery
    private static let sniffCheckEvery = 5

    private static let dnsQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        return q
    }()

    init() {}

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncSniffer()
                let text = await Shell.run(NettopParser.path, NettopParser.arguments, timeout: 15)
                // An empty or failed run would look like every connection closed, then reopened at full size.
                if text.hasPrefix(",bytes_in") {
                    let connections = await Task.detached(priority: .utility) { NettopParser.parse(text) }.value
                    guard let self else { return }
                    self.ingest(connections, at: Date())
                }
                try? await Task.sleep(for: .seconds(AppModel.shared.pollInterval))
            }
        }
    }

    func reset() {
        session = TrafficSession()
    }

    /// Re-checks the "website names" setting immediately (Settings calls this after a toggle or helper install).
    func refreshSniffer() {
        samplesSinceSniffCheck = Self.sniffCheckEvery
        Task { await syncSniffer() }
    }

    /// Keeps the SNI reader on the interface that carries traffic (the VPN tunnel when one is up). Checked every few samples.
    private func syncSniffer() async {
        guard samplesSinceSniffCheck >= Self.sniffCheckEvery else {
            samplesSinceSniffCheck += 1
            return
        }
        samplesSinceSniffCheck = 0
        guard UserDefaults.standard.bool(forKey: Pref.sniffDomains) else {
            sniffer?.stop()
            sniffStatus = .off
            return
        }
        guard BPFHelper.hasAccess else {
            sniffer?.stop()
            sniffStatus = .needsHelper
            return
        }
        let route = await Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 4)
        guard let iface = route.split(separator: "\n").first(where: { $0.contains("interface:") })?
            .split(separator: ":").last?.trimmingCharacters(in: .whitespaces) else { return }
        if sniffer?.isRunning == true, sniffer?.interface == iface { return }
        let s = sniffer ?? SNISniffer { [weak self] ip, domain in
            Task { @MainActor in self?.learn(domain: domain, for: ip) }
        }
        sniffer = s
        do {
            try s.start(interface: iface)
            sniffStatus = .running(iface)
        } catch SNISniffer.StartError.noPermission {
            sniffStatus = .needsHelper
        } catch {
            sniffStatus = .failed("\(error)")
        }
    }

    private func learn(domain: String, for ip: String) {
        guard domains[ip] != domain else { return }
        domains[ip] = domain
        session.hosts[ip]?.domain = domain
    }

    var activeHostCount: Int {
        guard let lastSample else { return 0 }
        let cutoff = lastSample.addingTimeInterval(-Self.activeWindow)
        return session.hosts.values.lazy.filter { $0.lastSeen >= cutoff }.count
    }

    func icon(forBundle path: String) -> NSImage {
        if let cached = icons[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons[path] = image
        return image
    }

    private func ingest(_ connections: [NettopConnection], at now: Date) {
        let changed = tracker.ingest(connections)
        let elapsed = lastSample.map { now.timeIntervalSince($0) } ?? 1
        lastSample = now
        guard hasBaseline else { hasBaseline = true; return }

        let hideLocal = UserDefaults.standard.bool(forKey: Pref.hideLocalTraffic)
        var merged: [String: TrafficDelta] = [:]
        var bundlePaths: [String: String] = [:]
        for c in changed where !(hideLocal && NettopParser.isLocal(c.remoteHost)) {
            let app = identity(for: c)
            if let path = app.bundlePath { bundlePaths[app.name] = path }
            resolveName(c.remoteHost)
            resolveOwner(c.remoteHost)
            let key = c.remoteHost + "|" + app.name
            var d = merged[key] ?? TrafficDelta(host: c.remoteHost, hostName: domains[c.remoteHost] ?? names[c.remoteHost],
                                                process: app.name, bytesIn: 0, bytesOut: 0)
            d.bytesIn += c.bytesIn
            d.bytesOut += c.bytesOut
            merged[key] = d
        }
        let deltas = Array(merged.values)
        session.add(deltas, bundlePaths: bundlePaths, at: now, elapsed: elapsed)
        for d in deltas where session.hosts[d.host]?.owner == nil || session.hosts[d.host]?.domain == nil {
            session.hosts[d.host]?.owner = owners[d.host]
            session.hosts[d.host]?.domain = domains[d.host]
        }
        onDeltas?(deltas)
    }

    private func resolveOwner(_ ip: String) {
        guard UserDefaults.standard.bool(forKey: Pref.lookupOwners), !NettopParser.isLocal(ip),
              ownerLookedUp.insert(ip).inserted else { return }
        Self.dnsQueue.addOperation { [weak self] in
            guard let owner = OwnerLookup.owner(of: ip) else { return }
            Task { @MainActor in
                self?.owners[ip] = owner
                self?.session.hosts[ip]?.owner = owner
            }
        }
    }

    private func identity(for c: NettopConnection) -> AppIdentity {
        let key = "\(c.process).\(c.pid)"
        if let cached = identities[key] { return cached }
        let resolved = AppIdentity.resolve(pid: c.pid, fallback: c.process)
        identities[key] = resolved
        return resolved
    }

    private func resolveName(_ ip: String) {
        guard lookedUp.insert(ip).inserted else { return }
        Self.dnsQueue.addOperation { [weak self] in
            guard let name = TrafficDNS.lookup(ip) else { return }
            Task { @MainActor in
                self?.names[ip] = name
                self?.session.hosts[ip]?.name = name
            }
        }
    }
}

/// Display name and bundle for a process. nettop truncates names to ~15 characters, so look them up by pid.
struct AppIdentity: Equatable {
    var name: String
    var bundlePath: String?

    /// Helpers nested in an app bundle (e.g. "Brave Browser Helper") are attributed to the outermost app.
    static func resolve(pid: Int32, fallback: String) -> AppIdentity {
        var buffer = [CChar](repeating: 0, count: 4096) // PROC_PIDPATHINFO_MAXSIZE
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            let path = String(cString: buffer)
            if let app = path.range(of: ".app/") {
                let bundle = String(path[..<app.upperBound].dropLast())
                return AppIdentity(name: displayName(ofBundle: bundle), bundlePath: bundle)
            }
            return AppIdentity(name: (path as NSString).lastPathComponent, bundlePath: nil)
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            return AppIdentity(name: app.localizedName ?? fallback, bundlePath: app.bundleURL?.path)
        }
        return AppIdentity(name: fallback, bundlePath: nil)
    }

    static func displayName(ofBundle path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

enum TrafficDNS {
    /// Blocking PTR lookup; nil when the address has no name.
    static func lookup(_ ip: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(ip, nil, &hints, &info) == 0, let info else { return nil }
        defer { freeaddrinfo(info) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(cString: host)
    }
}
