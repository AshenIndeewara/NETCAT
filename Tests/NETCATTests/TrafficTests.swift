import XCTest
@testable import NETCAT

final class TrafficTests: XCTestCase {
    private let sample = """
    ,bytes_in,bytes_out,
    PacketTunnel.720,10318713,19276963,
    tcp4 192.168.8.215:63617<->192.248.22.59:443,5936,6957,
    tcp4 127.0.0.1:49183<->127.0.0.1:63612,13,12,
    syslogd.133,0,1832,
    udp4 *:65340<->*:*,0,1832,
    udp4 *:*<->*:*,,,
    Brave Browser H.924,471732,1357594,
    tcp6 fe80::1%en0.5353<->2606:4700::6810:84e5.443,100,200,
    python3.12.70190,6025,2070,
    udp6 fe80::1%en0.5353<->fe80::2%en0.5353,7,8,
    """

    private func conn(_ remote: String, _ bytesIn: UInt64, _ bytesOut: UInt64, local: String = "10.0.0.2:1") -> NettopConnection {
        NettopConnection(process: "app", pid: 1, local: local, remote: remote + ":443", remoteHost: remote, bytesIn: bytesIn, bytesOut: bytesOut)
    }

    func testParsesProcessesAndConnections() {
        let rows = NettopParser.parse(sample)
        XCTAssertEqual(rows.map(\.remoteHost), ["192.248.22.59", "127.0.0.1", "2606:4700::6810:84e5", "fe80::2"])
        XCTAssertEqual(rows[0].process, "PacketTunnel")
        XCTAssertEqual(rows[0].pid, 720)
        XCTAssertEqual(rows[0].bytesIn, 5936)
        XCTAssertEqual(rows[0].bytesOut, 6957)
        XCTAssertEqual(rows[2].process, "Brave Browser H")
        XCTAssertEqual(rows[2].pid, 924)
        XCTAssertEqual(rows[3].process, "python3.12")
        XCTAssertEqual(rows[3].pid, 70190)
    }

    func testLocalAddresses() {
        for local in ["127.0.0.1", "::1", "fe80::1", "febf::1", "169.254.3.4", "224.0.0.251", "ff02::fb", "10.1.2.3",
                      "172.16.0.1", "172.31.255.255", "192.168.8.1", "::ffff:192.168.1.1", "fd12::1"] {
            XCTAssertTrue(NettopParser.isLocal(local), local)
        }
        for remote in ["8.8.8.8", "172.32.0.1", "192.169.0.1", "2606:4700::1", "fec0::1", "::ffff:1.1.1.1"] {
            XCTAssertFalse(NettopParser.isLocal(remote), remote)
        }
    }

    func testDeltaTracking() {
        var tracker = ConnectionDeltaTracker()
        XCTAssertEqual(tracker.ingest([conn("1.1.1.1", 100, 50)]), [], "first sample is a baseline")

        let second = tracker.ingest([conn("1.1.1.1", 150, 50), conn("2.2.2.2", 30, 10)])
        let byHost = Dictionary(uniqueKeysWithValues: second.map { ($0.remoteHost, ($0.bytesIn, $0.bytesOut)) })
        XCTAssertEqual(byHost.count, 2)
        XCTAssertEqual(byHost["1.1.1.1"]?.0, 50)
        XCTAssertEqual(byHost["1.1.1.1"]?.1, 0)
        XCTAssertEqual(byHost["2.2.2.2"]?.0, 30, "new connections count in full")

        let third = tracker.ingest([conn("1.1.1.1", 20, 5), conn("2.2.2.2", 30, 10)])
        XCTAssertEqual(third.count, 1, "unchanged connections are dropped")
        XCTAssertEqual(third.first?.bytesIn, 20, "a counter that went backwards counts as the delta")
        XCTAssertEqual(third.first?.bytesOut, 5)
    }

    func testDuplicateKeysAreSummed() {
        var tracker = ConnectionDeltaTracker()
        _ = tracker.ingest([])
        let out = tracker.ingest([conn("1.1.1.1", 1, 2), conn("1.1.1.1", 3, 4)])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.bytesIn, 4)
        XCTAssertEqual(out.first?.bytesOut, 6)
    }

    func testSessionAggregation() {
        var s = TrafficSession()
        let t0 = Date()
        s.add([TrafficDelta(host: "1.1.1.1", hostName: nil, process: "Safari", bytesIn: 1000, bytesOut: 200),
               TrafficDelta(host: "1.1.1.1", hostName: "one.one", process: "curl", bytesIn: 10, bytesOut: 0),
               TrafficDelta(host: "8.8.8.8", hostName: nil, process: "Safari", bytesIn: 0, bytesOut: 400)],
              bundlePaths: ["Safari": "/Applications/Safari.app"], at: t0, elapsed: 2)
        XCTAssertEqual(s.totalIn, 1010)
        XCTAssertEqual(s.totalOut, 600)
        XCTAssertEqual(s.hosts["1.1.1.1"]?.processes, ["Safari", "curl"])
        XCTAssertEqual(s.hosts["1.1.1.1"]?.name, "one.one")
        XCTAssertEqual(s.hosts["1.1.1.1"]?.rateIn, 505)
        XCTAssertEqual(s.apps["Safari"]?.hosts.count, 2)
        XCTAssertEqual(s.apps["Safari"]?.bytesOut, 600)
        XCTAssertEqual(s.apps["Safari"]?.bundlePath, "/Applications/Safari.app")

        let t1 = t0.addingTimeInterval(2)
        s.add([TrafficDelta(host: "8.8.8.8", hostName: nil, process: "Safari", bytesIn: 4, bytesOut: 0)], at: t1, elapsed: 2)
        XCTAssertEqual(s.hosts["1.1.1.1"]?.rateIn, 0, "idle hosts drop to zero rate")
        XCTAssertEqual(s.hosts["1.1.1.1"]?.lastSeen, t0)
        XCTAssertEqual(s.hosts["8.8.8.8"]?.firstSeen, t0)
        XCTAssertEqual(s.hosts["8.8.8.8"]?.lastSeen, t1)
        XCTAssertEqual(s.apps["Safari"]?.rateIn, 2)
    }

    func testSortAndSearch() {
        let now = Date()
        let items = [
            TrafficItem(id: "a", isApp: false, title: "alpha.com", subtitle: "", searchText: "1.1.1.1 alpha.com Safari", bytesIn: 10, bytesOut: 90, rateIn: 0, rateOut: 0, lastSeen: now),
            TrafficItem(id: "b", isApp: false, title: "beta.com", subtitle: "", searchText: "2.2.2.2 beta.com curl", bytesIn: 50, bytesOut: 0, rateIn: 0, rateOut: 0, lastSeen: now.addingTimeInterval(5)),
        ]
        XCTAssertEqual(TrafficItem.visible(items, query: "", sort: .total).map(\.id), ["a", "b"])
        XCTAssertEqual(TrafficItem.visible(items, query: "", sort: .download).map(\.id), ["b", "a"])
        XCTAssertEqual(TrafficItem.visible(items, query: "", sort: .recent).map(\.id), ["b", "a"])
        XCTAssertEqual(TrafficItem.visible(items, query: "safari", sort: .total).map(\.id), ["a"])
    }
}
