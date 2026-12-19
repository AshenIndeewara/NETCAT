import SwiftUI

@MainActor
final class DeviceScanner: ObservableObject {
    @Published private(set) var devices: [LANDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var lastScan: Date?
    @Published private(set) var network: NetworkInfo?
    @Published private(set) var hasScanned = false
    /// Scan finished but only this Mac and the router answered: usually Local Network access is denied.
    @Published private(set) var looksPermissionDenied = false

    private var store = DeviceStore()
    private var live: [ScanHit] = []
    private var started = false

    init() { rebuild() }

    func start() {
        guard !started else { return }
        started = true
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let d = UserDefaults.standard
                if d.bool(forKey: Pref.autoScanDevices), !isScanning {
                    let minutes = max(1, (d.object(forKey: Pref.deviceScanMinutes) as? Int) ?? 10)
                    if lastScan.map({ Date().timeIntervalSince($0) >= Double(minutes) * 60 }) ?? true { await scan() }
                }
                // Short tick so changed prefs and a re-joined network are picked up without a restart.
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func scanNow() {
        guard !isScanning else { return }
        Task { await scan() }
    }

    /// Clears custom names, trusted marks and the known list. Devices online right now are re-seeded silently.
    func resetLabels() {
        store.reset()
        _ = store.apply(live, now: Date())
        rebuild()
    }

    func rename(_ mac: String, to name: String) {
        store.rename(mac, to: name)
        rebuild()
    }

    func setTrusted(_ mac: String, _ trusted: Bool) {
        store.setTrusted(mac, trusted)
        rebuild()
    }

    // MARK: - Scanning

    private func scan() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        guard let net = await NetworkInfo.current() else {
            network = nil
            live = []
            looksPermissionDenied = false
            hasScanned = true
            rebuild()
            return
        }
        network = net

        // Bonjour, router DNS, ping and the ARP sweep run side by side; whole scan is ~10s.
        let hostIPs = net.hosts.map(IPv4.string)
        let resolver = BonjourResolver()
        async let bonjour = resolver.run()
        async let routerNames = RouterDNS.names(for: hostIPs, gateway: net.gateway)
        async let pingers = PingSweep.responders(hostIPs)
        await Sweeper.sweep(net)
        try? await Task.sleep(for: .milliseconds(2500)) // let slow (power-saving) devices answer ARP
        let entries = ARP.parse(await Shell.run("/usr/sbin/arp", ["-an"], timeout: 5))
            .filter { $0.interface == net.interface && net.contains($0.ip) && $0.ip != net.ip && !MAC.isMasked($0.mac) }
        let names = await bonjour
        let router = await routerNames
        var pinged = await pingers
        // Router names outlive the device (DHCP lease), so they only label devices; a named host that
        // didn't answer gets a slower second chance because sleeping phones can take ~2s to reply.
        pinged.formUnion(await PingSweep.responders(Array(Set(router.keys).subtracting(pinged)), count: 3, timeout: 4))

        let arpMAC = Dictionary(entries.map { ($0.ip, $0.mac) }) { a, _ in a }
        var ips = Set(arpMAC.keys).union(pinged).union(names.services.keys.filter(net.contains))
        if let gw = net.gateway { ips.insert(gw) }
        ips.remove(net.ip)

        let dns = await withTaskGroup(of: (String, String?).self) { group in
            for ip in ips where router[ip] == nil { group.addTask { (ip, await ReverseDNS.lookup(ip)) } }
            var out = router
            for await (ip, name) in group { if let name { out[ip] = name } }
            return out
        }

        var hits = [ScanHit(mac: net.mac.flatMap { MAC.isMasked($0) ? nil : $0 } ?? "self", ip: net.ip,
                            bonjourName: Host.current().localizedName, services: [], isSelf: true, isGateway: false)]
        for ip in ips {
            let bonjourName = names.bestName(for: ip)
            hits.append(ScanHit(mac: DeviceKey.make(mac: arpMAC[ip], name: dns[ip] ?? bonjourName, ip: ip), ip: ip,
                                bonjourName: bonjourName, dnsName: dns[ip],
                                services: names.services[ip] ?? [], isSelf: false, isGateway: ip == net.gateway))
        }
        var seenKeys = Set<String>()
        hits = hits.filter { seenKeys.insert($0.mac).inserted }
        live = hits
        let fresh = store.apply(hits, now: Date())
        lastScan = Date()
        hasScanned = true
        looksPermissionDenied = !hits.contains { !$0.isSelf && !$0.isGateway }

        if UserDefaults.standard.bool(forKey: Pref.newDeviceAlerts) {
            for h in fresh {
                let vendor = OUI.vendor(forMAC: h.mac)
                Notifier.send(id: "netcat.newdevice.\(h.mac)", title: "New device on your network",
                              body: DeviceNaming.alertText(name: h.liveName, vendor: vendor, ip: h.ip))
            }
        }
        rebuild()
    }

    // MARK: - View model

    private func rebuild() {
        var list: [LANDevice] = []
        var online = Set<String>()
        for h in live {
            online.insert(h.mac)
            let r = store.records[h.mac]
            let vendor = OUI.vendor(forMAC: h.mac) ?? r?.vendor
            list.append(LANDevice(
                mac: h.mac, ip: h.ip, name: h.liveName ?? r?.lastKnownName, customName: r?.customName, vendor: vendor,
                symbol: r?.symbol ?? DeviceKind.symbol(name: h.liveName, vendor: vendor, services: h.services, isGateway: h.isGateway, isSelf: h.isSelf),
                isOnline: true, isSelf: h.isSelf, isGateway: h.isGateway, isNew: (r?.isNew ?? false) && !(r?.trusted ?? false),
                trusted: r?.trusted ?? false, firstSeen: r?.firstSeen ?? Date(), lastSeen: r?.lastSeen ?? Date()))
        }
        list.sort {
            if $0.isSelf != $1.isSelf { return $0.isSelf }
            if $0.isGateway != $1.isGateway { return $0.isGateway }
            return (IPv4.parse($0.ip) ?? 0) < (IPv4.parse($1.ip) ?? 0)
        }
        let offline = store.records.filter { !online.contains($0.key) && !MAC.isMasked($0.key) }.sorted { $0.value.lastSeen > $1.value.lastSeen }.map { mac, r in
            LANDevice(mac: mac, ip: r.lastIP ?? "—", name: r.lastKnownName, customName: r.customName, vendor: r.vendor,
                      symbol: r.symbol ?? "questionmark.circle", isOnline: false, isNew: r.isNew && !r.trusted,
                      trusted: r.trusted, firstSeen: r.firstSeen, lastSeen: r.lastSeen)
        }
        withAnimation(.smooth) { devices = list + offline }
    }
}
