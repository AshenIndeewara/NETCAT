import XCTest
@testable import NETCAT

final class HealthTests: XCTestCase {
    // MARK: - Wi-Fi Signal Quality

    func testSignalQualityThresholds() {
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -45), .excellent)
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -54), .excellent)
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -55), .good)
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -66), .good)
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -67), .fair)
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -74), .fair)
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -75), .poor)
        XCTAssertEqual(HealthLogic.signalQuality(rssi: -90), .poor)
    }

    func testSignalFractionClamped() {
        XCTAssertEqual(HealthLogic.signalFraction(rssi: -40), 1.0)
        XCTAssertEqual(HealthLogic.signalFraction(rssi: -100), 0.15)
        XCTAssertEqual(HealthLogic.signalFraction(rssi: -70), 0.5, accuracy: 0.001)
    }

    // MARK: - Route & VPN Parsing

    func testParseRouteStandardWiFi() {
        let output = """
           route to: default
        destination: default
               mask: default
            gateway: 192.168.1.1
          interface: en0
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
        """
        let route = HealthLogic.parseRoute(output)
        XCTAssertEqual(route.gateway, "192.168.1.1")
        XCTAssertEqual(route.interface, "en0")
        XCTAssertFalse(route.isVPN)
    }

    func testParseRouteVPNWithoutGateway() {
        let output = """
           route to: default
        destination: default
               mask: default
          interface: utun4
              flags: <UP,DONE,CLONING,STATIC,GLOBAL>
        """
        let route = HealthLogic.parseRoute(output)
        XCTAssertNil(route.gateway)
        XCTAssertEqual(route.interface, "utun4")
        XCTAssertTrue(route.isVPN)
    }

    func testParseRouteIgnoresLinkGateway() {
        let output = """
            gateway: link#18
          interface: utun2
        """
        let route = HealthLogic.parseRoute(output)
        XCTAssertNil(route.gateway)
        XCTAssertTrue(route.isVPN)
    }

    func testVPNInterfaceDetection() {
        XCTAssertTrue(HealthLogic.isVPNInterface("utun0"))
        XCTAssertTrue(HealthLogic.isVPNInterface("utun12"))
        XCTAssertTrue(HealthLogic.isVPNInterface("ipsec0"))
        XCTAssertTrue(HealthLogic.isVPNInterface("ppp0"))
        XCTAssertFalse(HealthLogic.isVPNInterface("en0"))
        XCTAssertFalse(HealthLogic.isVPNInterface("lo0"))
        XCTAssertFalse(HealthLogic.isVPNInterface(nil))
    }

    // MARK: - Ping Parsing & Loss

    func testParsePingMs() {
        let ok = """
        PING 1.1.1.1 (1.1.1.1): 56 data bytes
        64 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=12.345 ms

        --- 1.1.1.1 ping statistics ---
        1 packets transmitted, 1 packets received, 0.0% packet loss
        """
        XCTAssertEqual(HealthLogic.parsePingMs(ok) ?? -1, 12.345, accuracy: 0.0001)

        let timeout = """
        PING 192.168.1.1 (192.168.1.1): 56 data bytes

        --- 192.168.1.1 ping statistics ---
        1 packets transmitted, 0 packets received, 100.0% packet loss
        """
        XCTAssertNil(HealthLogic.parsePingMs(timeout))
        XCTAssertNil(HealthLogic.parsePingMs(""))
    }

    func testLossFraction() {
        XCTAssertEqual(HealthLogic.lossFraction(samples: []), 0)
        XCTAssertEqual(HealthLogic.lossFraction(samples: [10, 12, 14]), 0)
        XCTAssertEqual(HealthLogic.lossFraction(samples: [10, nil, 14, nil]), 0.5)
        XCTAssertEqual(HealthLogic.lossFraction(samples: [nil, nil]), 1.0)
    }

    // MARK: - Connection Diagnosis

    func testDiagnosisCases() {
        XCTAssertEqual(
            HealthLogic.diagnose(gateway: [2, 3, 2], internet: [14, 15, 16], hasGateway: true, isOnline: true).message,
            "Connection looks healthy"
        )
        XCTAssertEqual(
            HealthLogic.diagnose(gateway: [45, 52, 60], internet: [70, 80, 90], hasGateway: true, isOnline: true).message,
            "Your Wi-Fi is the bottleneck"
        )
        XCTAssertEqual(
            HealthLogic.diagnose(gateway: [2, nil, 3, nil], internet: [15, 16, 17, 18], hasGateway: true, isOnline: true).message,
            "Your Wi-Fi is the bottleneck"
        )
        XCTAssertEqual(
            HealthLogic.diagnose(gateway: [2, 3, 2], internet: [140, 160, 155], hasGateway: true, isOnline: true).message,
            "Your ISP or VPN is slow"
        )
        XCTAssertEqual(
            HealthLogic.diagnose(gateway: [], internet: [nil, nil, 150], hasGateway: false, isOnline: true).message,
            "Your ISP or VPN is slow"
        )
        XCTAssertEqual(
            HealthLogic.diagnose(gateway: [], internet: [], hasGateway: false, isOnline: false).message,
            "Offline"
        )
    }

    // MARK: - High-Ping Alert State Machine

    func testPingAlertConsecutiveSamplesAndCooldown() {
        var tracker = PingAlertTracker()
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // Two high samples then a normal sample resets streak.
        XCTAssertFalse(tracker.record(pingMs: 180, enabled: true, thresholdMs: 150, now: t0))
        XCTAssertFalse(tracker.record(pingMs: 190, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(2)))
        XCTAssertFalse(tracker.record(pingMs: 40, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(4)))

        // Three consecutive high samples fire once.
        XCTAssertFalse(tracker.record(pingMs: 160, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(6)))
        XCTAssertFalse(tracker.record(pingMs: 170, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(8)))
        XCTAssertTrue(tracker.record(pingMs: 180, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(10)))

        // Within 10-minute cooldown, 3 more high samples do not fire.
        XCTAssertFalse(tracker.record(pingMs: 200, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(100)))
        XCTAssertFalse(tracker.record(pingMs: 200, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(102)))
        XCTAssertFalse(tracker.record(pingMs: 200, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(104)))

        // After 10 minutes, alert can fire again.
        XCTAssertTrue(tracker.record(pingMs: 200, enabled: true, thresholdMs: 150, now: t0.addingTimeInterval(615)))

        // Disabled setting never fires.
        XCTAssertFalse(tracker.record(pingMs: 999, enabled: false, thresholdMs: 150, now: t0.addingTimeInterval(2000)))
    }

    // MARK: - Channel Advice

    func testChannelAdvice24GHz() {
        let nearby: [NearbyNetwork] =
            (0..<9).map { _ in NearbyNetwork(ssid: "Net", rssi: -65, channel: 6, band: .band2_4GHz) } +
            (0..<4).map { _ in NearbyNetwork(ssid: "Net", rssi: -70, channel: 1, band: .band2_4GHz) } +
            (0..<1).map { _ in NearbyNetwork(ssid: "Net", rssi: -75, channel: 11, band: .band2_4GHz) }

        let advice = HealthLogic.channelAdvice(currentChannel: 6, currentBand: .band2_4GHz, nearby: nearby)
        XCTAssertEqual(advice, "Channel 6 is crowded (9 networks). Channel 11 is quieter.")

        let alreadyBest = HealthLogic.channelAdvice(currentChannel: 11, currentBand: .band2_4GHz, nearby: nearby)
        XCTAssertEqual(alreadyBest, "Channel 11 looks clear (1 network).")
    }

    func testChannelAdvice5GHzRecommendsQuietChannel() {
        let nearby = (0..<5).map { _ in NearbyNetwork(ssid: "Five", rssi: -60, channel: 36, band: .band5GHz) }
        let advice = HealthLogic.channelAdvice(currentChannel: 36, currentBand: .band5GHz, nearby: nearby)
        XCTAssertEqual(advice, "Channel 36 is crowded (5 networks). Channel 40 is quieter.")
    }

    // MARK: - Public IP & Speed Test Helpers

    func testPublicIPDecodingAndISPCleanup() throws {
        let json = """
        {"ip":"203.0.113.42","city":"San Francisco","country":"US","org":"AS13335 Cloudflare, Inc."}
        """.data(using: .utf8)!
        let info = try JSONDecoder().decode(PublicIPInfo.self, from: json)
        XCTAssertEqual(info.ip, "203.0.113.42")
        XCTAssertEqual(info.isp, "Cloudflare, Inc.")
        XCTAssertEqual(info.location, "San Francisco, US")
        XCTAssertEqual(HealthLogic.cleanISP("Acme Broadband"), "Acme Broadband")
    }

    func testMedianAndThroughputMath() {
        XCTAssertNil(HealthLogic.median([]))
        XCTAssertEqual(HealthLogic.median([30, 10, 20]), 20)
        XCTAssertEqual(HealthLogic.median([40, 10, 20, 30]), 25)
        XCTAssertEqual(HealthLogic.mbps(bytes: 25_000_000, seconds: 2.0), 100.0, accuracy: 0.001)
        XCTAssertEqual(HealthLogic.mbPerSec(fromMbps: 100.0), 12.5, accuracy: 0.001)
    }

    func testSpeedTestResultPersistence() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "netcat.health.tests.\(UUID().uuidString)"))
        let sample = SpeedTestResult(date: Date(timeIntervalSince1970: 1_700_000_000), pingMs: 14.2, downloadMbps: 240.5, uploadMbps: 85.0)
        sample.save(to: suite)
        XCTAssertNotNil(suite.data(forKey: "health.lastSpeedTest"))
        let loaded = SpeedTestResult.load(from: suite)
        XCTAssertEqual(loaded, sample)
    }

    func testCloudflareMetaDecoding() {
        let json = #"{"clientIp":"104.28.254.46","asOrganization":"Cloudflare London, LLC","country":"SG","city":"Singapore"}"#
        let info = PublicIPInfo.fromCloudflareMeta(Data(json.utf8))
        XCTAssertEqual(info?.ip, "104.28.254.46")
        XCTAssertEqual(info?.isp, "Cloudflare London, LLC")
        XCTAssertEqual(info?.location, "Singapore, SG")
        XCTAssertNil(PublicIPInfo.fromCloudflareMeta(Data("{}".utf8)))
    }
}
