import CoreLocation
import CoreWLAN
import Foundation
import Network
import SwiftUI

@MainActor
final class NetworkHealthMonitor: ObservableObject {
    // MARK: - Wi-Fi
    @Published private(set) var wifi: WiFiSnapshot?
    @Published private(set) var nearbyNetworks: [NearbyNetwork] = []
    @Published private(set) var isScanningNearby = false
    @Published private(set) var nearbyScanError: String?
    @Published private(set) var channelAdvice: String?

    // MARK: - Ping & Route
    @Published private(set) var route = HealthRouteInfo()
    @Published private(set) var gatewayHistory: [Double?] = []
    @Published private(set) var internetHistory: [Double?] = []
    @Published private(set) var latencyTarget = LatencyTarget.current
    @Published private(set) var diagnosis = ConnectionDiagnosis(message: "Checking connection…", severity: .pending)

    // MARK: - Public IP & Online State
    @Published private(set) var isOnline = true
    @Published private(set) var publicIP: PublicIPInfo?
    @Published private(set) var isFetchingPublicIP = false

    // MARK: - Speed Test
    @Published private(set) var speedTestPhase: SpeedTestPhase = .idle
    @Published private(set) var speedTestLiveValue: Double = 0
    @Published private(set) var speedTestProgress: Double = 0
    @Published private(set) var speedTestPingMs: Double?
    @Published private(set) var speedTestDownMbps: Double?
    @Published private(set) var speedTestUpMbps: Double?
    @Published private(set) var lastSpeedTest: SpeedTestResult?

    // MARK: - Derived Ping Metrics
    var latestGatewayMs: Double? { gatewayHistory.last ?? nil }
    var latestInternetMs: Double? { internetHistory.last ?? nil }
    var gatewayLoss: Double { HealthLogic.lossFraction(samples: gatewayHistory) }
    var internetLoss: Double { HealthLogic.lossFraction(samples: internetHistory) }
    var combinedLoss: Double { max(gatewayLoss, internetLoss) }
    var gatewaySparkline: [Double] { gatewayHistory.map { $0 ?? 0 } }
    var internetSparkline: [Double] { internetHistory.map { $0 ?? 0 } }

    private var pollTask: Task<Void, Never>?
    private var ipFetchTask: Task<Void, Never>?
    private var speedTestTask: Task<Void, Never>?
    private var speedTestRunner: SpeedTestRunner?

    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "com.ashen.netcat.health.path")
    private var lastPathSignature = ""
    private var lastIPFetchDate: Date?
    private var alertTracker = PingAlertTracker()
    private let internetProbe = InternetLatencyProbe()

    private var locationManager: CLLocationManager?
    private var locationDelegate: LocationAuthDelegate?
    private var didRequestLocation = false

    init() {
        lastSpeedTest = SpeedTestResult.load()
    }

    func start() {
        guard pollTask == nil else { return }
        requestLocationOnce()
        startPathMonitor()

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollOnce()
                let interval = max(1.0, AppModel.shared.pollInterval)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    // MARK: - Nearby Wi-Fi Scan

    func scanNearbyNetworks() {
        guard !isScanningNearby else { return }
        isScanningNearby = true
        nearbyScanError = nil

        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.performNearbyScan()
            }.value
            guard let self else { return }
            self.isScanningNearby = false
            switch result {
            case .success(let networks):
                self.nearbyNetworks = networks
                if let wifi = self.wifi, wifi.isConnected {
                    self.channelAdvice = HealthLogic.channelAdvice(
                        currentChannel: wifi.channelNumber,
                        currentBand: wifi.channelBand,
                        nearby: networks
                    )
                } else {
                    self.channelAdvice = nil
                }
            case .failure(let error):
                self.nearbyScanError = error.localizedDescription
            }
        }
    }

    // MARK: - Speed Test

    func startSpeedTest() {
        cancelSpeedTest()
        speedTestPingMs = nil
        speedTestDownMbps = nil
        speedTestUpMbps = nil
        speedTestLiveValue = 0
        speedTestProgress = 0
        speedTestPhase = .latency

        let runner = SpeedTestRunner()
        speedTestRunner = runner

        speedTestTask = Task { [weak self] in
            do {
                let result = try await runner.run(
                    onPhase: { [weak self] phase in
                        Task { @MainActor [weak self] in
                            guard let self, self.speedTestRunner === runner else { return }
                            withAnimation(.smooth) {
                                self.speedTestPhase = phase
                                self.speedTestProgress = 0
                            }
                        }
                    },
                    onLiveUpdate: { [weak self] value, progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.speedTestRunner === runner else { return }
                            self.speedTestLiveValue = value
                            self.speedTestProgress = progress
                        }
                    },
                    onPingReady: { [weak self] ms in
                        Task { @MainActor [weak self] in
                            self?.speedTestPingMs = ms
                        }
                    },
                    onDownloadReady: { [weak self] mbps in
                        Task { @MainActor [weak self] in
                            self?.speedTestDownMbps = mbps
                        }
                    }
                )
                guard let self, self.speedTestRunner === runner else { return }
                result.save()
                self.lastSpeedTest = result
                self.speedTestPingMs = result.pingMs
                self.speedTestDownMbps = result.downloadMbps
                self.speedTestUpMbps = result.uploadMbps
                self.speedTestLiveValue = result.downloadMbps
                self.speedTestProgress = 1
                withAnimation(.smooth) { self.speedTestPhase = .done }
                self.speedTestRunner = nil
            } catch is CancellationError {
                guard let self, self.speedTestRunner === runner else { return }
                self.speedTestRunner = nil
                withAnimation(.smooth) {
                    self.speedTestPhase = .idle
                    self.speedTestLiveValue = 0
                    self.speedTestProgress = 0
                }
            } catch {
                guard let self, self.speedTestRunner === runner else { return }
                self.speedTestRunner = nil
                withAnimation(.smooth) {
                    self.speedTestPhase = .failed(error.localizedDescription)
                    self.speedTestProgress = 0
                }
            }
        }
    }

    func cancelSpeedTest() {
        speedTestRunner?.cancel()
        speedTestRunner = nil
        speedTestTask?.cancel()
        speedTestTask = nil
        if speedTestPhase.isRunning {
            withAnimation(.smooth) {
                speedTestPhase = .idle
                speedTestLiveValue = 0
                speedTestProgress = 0
            }
        }
    }

    // MARK: - Polling

    private func pollOnce() async {
        async let wifiSnap = Task.detached(priority: .utility) { Self.readWiFiSnapshot() }.value
        async let routeOutput = Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 4)

        let (newWiFi, routeText) = await (wifiSnap, routeOutput)
        wifi = newWiFi

        var newRoute = HealthLogic.parseRoute(routeText)
        // A VPN tunnel owns the default route with no IP gateway; the Wi-Fi router is still on the scoped route.
        if newRoute.gateway == nil, newRoute.isVPN, let lan = NetworkInfo.physicalIPv4Interface() {
            let lanGateway = HealthLogic.parseRoute(await Shell.run("/sbin/route", ["-n", "get", "-ifscope", lan, "default"], timeout: 4)).gateway
            if IPv4.isPrivate(lanGateway) { newRoute.gateway = lanGateway }
        }
        let routeChanged = newRoute != route
        route = newRoute
        if newRoute.gateway == nil {
            gatewayHistory.removeAll()
        }

        if let newWiFi, newWiFi.isConnected, !nearbyNetworks.isEmpty {
            channelAdvice = HealthLogic.channelAdvice(
                currentChannel: newWiFi.channelNumber,
                currentBand: newWiFi.channelBand,
                nearby: nearbyNetworks
            )
        }

        if isOnline {
            let gatewayIP = newRoute.gateway
            async let gwPing: Double? = gatewayIP != nil ? Self.ping(host: gatewayIP!) : nil
            let target = LatencyTarget.current
            if target != latencyTarget {
                latencyTarget = target
                internetHistory.removeAll()
            }
            let probe = internetProbe
            async let inetPing: Double? = {
                if let ms = await probe.measure(host: target) { return ms }
                // Custom hosts may not speak HTTPS; ICMP still works when no VPN drops it.
                return target == LatencyTarget.default ? nil : await Self.ping(host: target)
            }()
            let (gwMs, inetMs) = await (gwPing, inetPing)

            if gatewayIP != nil {
                gatewayHistory = Array((gatewayHistory + [gwMs]).suffix(60))
            }
            internetHistory = Array((internetHistory + [inetMs]).suffix(60))

            checkPingAlert(internetMs: inetMs)
        }

        diagnosis = HealthLogic.diagnose(
            gateway: gatewayHistory,
            internet: internetHistory,
            hasGateway: newRoute.gateway != nil,
            isOnline: isOnline
        )

        let ipRefreshDue = lastIPFetchDate.map { Date().timeIntervalSince($0) >= 600 } ?? true
        if isOnline && (ipRefreshDue || routeChanged) {
            refreshPublicIP(debounce: routeChanged && !ipRefreshDue)
        }
    }

    private func checkPingAlert(internetMs: Double?) {
        let enabled = UserDefaults.standard.bool(forKey: Pref.pingAlertEnabled)
        let rawThreshold = UserDefaults.standard.double(forKey: Pref.pingAlertMs)
        let threshold = rawThreshold > 0 ? rawThreshold : 150.0
        if alertTracker.record(pingMs: internetMs, enabled: enabled, thresholdMs: threshold), let ms = internetMs {
            Notifier.send(
                id: "health.highPing",
                title: "High Latency Detected",
                body: String(format: "Internet ping has stayed above %.0f ms (currently %.0f ms).", threshold, ms)
            )
        }
    }

    // MARK: - Path Monitor & Public IP

    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let sig = "\(path.status)-\(path.availableInterfaces.map(\.name).joined(separator: ","))"
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = sig != self.lastPathSignature
                self.lastPathSignature = sig
                self.isOnline = online
                if !online {
                    self.diagnosis = ConnectionDiagnosis(message: "Offline", severity: .poor)
                } else if changed {
                    self.refreshPublicIP(debounce: true)
                }
            }
        }
        pathMonitor.start(queue: pathQueue)
    }

    private func refreshPublicIP(debounce: Bool) {
        ipFetchTask?.cancel()
        ipFetchTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(for: .seconds(1.5))
            }
            guard !Task.isCancelled, let self, self.isOnline else { return }
            self.isFetchingPublicIP = true
            defer { self.isFetchingPublicIP = false }

            // Cloudflare first; ipinfo.io as a fallback. On failure keep any previously known IP.
            var cf = URLRequest(url: URL(string: "https://speed.cloudflare.com/meta")!)
            cf.timeoutInterval = 10
            // The endpoint returns {} without a browser-like referer.
            cf.setValue("https://speed.cloudflare.com/", forHTTPHeaderField: "Referer")
            var ipinfo = URLRequest(url: URL(string: "https://ipinfo.io/json")!)
            ipinfo.timeoutInterval = 10
            ipinfo.setValue("application/json", forHTTPHeaderField: "Accept")

            var info: PublicIPInfo?
            if let (data, response) = try? await URLSession.shared.data(for: cf), (response as? HTTPURLResponse)?.statusCode == 200 {
                info = PublicIPInfo.fromCloudflareMeta(data)
            }
            if info == nil, let (data, response) = try? await URLSession.shared.data(for: ipinfo), (response as? HTTPURLResponse)?.statusCode == 200 {
                info = try? JSONDecoder().decode(PublicIPInfo.self, from: data)
            }
            guard !Task.isCancelled else { return }
            // Refresh is due 600s after this date: success waits 10 min, failure retries in 1 min.
            self.lastIPFetchDate = info == nil ? Date().addingTimeInterval(-540) : Date()
            if let info { self.publicIP = info }
        }
    }

    // MARK: - CoreLocation

    private func requestLocationOnce() {
        guard !didRequestLocation else { return }
        didRequestLocation = true

        let manager = CLLocationManager()
        let delegate = LocationAuthDelegate { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.wifi = await Task.detached(priority: .utility) { Self.readWiFiSnapshot() }.value
            }
        }
        manager.delegate = delegate
        locationManager = manager
        locationDelegate = delegate

        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    // MARK: - Background Probes

    private nonisolated static func ping(host: String) async -> Double? {
        let output: String
        if host.contains(":") {
            output = await Shell.run("/sbin/ping6", ["-c", "1", host], timeout: 2.5)
        } else {
            output = await Shell.run("/sbin/ping", ["-c", "1", "-t", "2", host], timeout: 4)
        }
        return HealthLogic.parsePingMs(output)
    }

    private nonisolated static func readWiFiSnapshot() -> WiFiSnapshot? {
        guard let iface = CWWiFiClient.shared().interface() else { return nil }
        let name = iface.interfaceName ?? "en0"
        let power = iface.powerOn()
        let channel = iface.wlanChannel()
        let rssi = iface.rssiValue()
        let connected = power && channel != nil && rssi != 0

        return WiFiSnapshot(
            interfaceName: name,
            powerOn: power,
            isConnected: connected,
            ssid: connected ? iface.ssid() : nil,
            rssi: connected ? rssi : 0,
            noise: connected ? iface.noiseMeasurement() : 0,
            channelNumber: channel?.channelNumber ?? 0,
            channelBand: mapBand(channel?.channelBand),
            channelWidth: mapWidth(channel?.channelWidth),
            transmitRate: connected ? iface.transmitRate() : 0,
            security: mapSecurity(iface.security())
        )
    }

    private nonisolated static func performNearbyScan() -> Result<[NearbyNetwork], Error> {
        guard let iface = CWWiFiClient.shared().interface() else {
            return .success([])
        }
        do {
            let found = try iface.scanForNetworks(withName: nil)
            let networks = found.map { net in
                NearbyNetwork(
                    ssid: net.ssid,
                    rssi: net.rssiValue,
                    channel: net.wlanChannel?.channelNumber ?? 0,
                    band: mapBand(net.wlanChannel?.channelBand)
                )
            }
            .sorted { $0.rssi > $1.rssi }
            return .success(networks)
        } catch {
            return .failure(error)
        }
    }

    private nonisolated static func mapBand(_ band: CWChannelBand?) -> WiFiBand {
        switch band {
        case .band2GHz: .band2_4GHz
        case .band5GHz: .band5GHz
        case .band6GHz: .band6GHz
        default: .unknown
        }
    }

    private nonisolated static func mapWidth(_ width: CWChannelWidth?) -> String {
        switch width {
        case .width20MHz: "20 MHz"
        case .width40MHz: "40 MHz"
        case .width80MHz: "80 MHz"
        case .width160MHz: "160 MHz"
        default: "—"
        }
    }

    private nonisolated static func mapSecurity(_ sec: CWSecurity) -> String {
        switch sec {
        case .none: "Open"
        case .WEP: "WEP"
        case .wpaPersonal: "WPA"
        case .wpaPersonalMixed: "WPA/WPA2"
        case .wpa2Personal: "WPA2"
        case .personal: "WPA2/WPA3"
        case .dynamicWEP: "Dynamic WEP"
        case .wpaEnterprise: "WPA Enterprise"
        case .wpaEnterpriseMixed: "WPA/WPA2 Ent."
        case .wpa2Enterprise: "WPA2 Enterprise"
        case .enterprise: "Enterprise"
        case .wpa3Personal: "WPA3"
        case .wpa3Enterprise: "WPA3 Enterprise"
        case .wpa3Transition: "WPA2/WPA3"
        case .OWE: "OWE"
        case .oweTransition: "OWE Transition"
        case .unknown: "Unknown"
        @unknown default: "Unknown"
        }
    }
}

private final class LocationAuthDelegate: NSObject, CLLocationManagerDelegate {
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onChange()
    }
}
