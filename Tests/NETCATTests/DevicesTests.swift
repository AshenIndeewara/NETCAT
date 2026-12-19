import XCTest
@testable import NETCAT

final class DevicesTests: XCTestCase {
    func testMACNormalizeAndPrivate() {
        XCTAssertEqual(MAC.normalize("94:83:c4:1:2:3"), "94:83:c4:01:02:03")
        XCTAssertEqual(MAC.normalize("AA:BB:CC:DD:EE:FF"), "aa:bb:cc:dd:ee:ff")
        XCTAssertNil(MAC.normalize("(incomplete)"))
        XCTAssertNil(MAC.normalize("1:2:3"))
        XCTAssertTrue(OUI.isPrivate("da:a1:19:00:00:01"))
        XCTAssertTrue(OUI.isPrivate("12:34:56:78:9a:bc"))
        XCTAssertFalse(OUI.isPrivate("94:83:c4:01:02:03"))
        XCTAssertNil(OUI.vendor(forMAC: "da:a1:19:00:00:01"))
        XCTAssertEqual(OUI.vendor(forMAC: "b8:27:eb:01:02:03"), "Raspberry Pi")
    }

    func testPrivateAddressGuard() {
        for ip in ["10.0.0.1", "172.16.5.1", "172.31.255.254", "192.168.8.1", "169.254.1.1"] { XCTAssertTrue(IPv4.isPrivate(ip), ip) }
        for ip in ["1.1.1.1", "172.32.0.1", "192.169.0.1", "8.8.8.8", "nope"] { XCTAssertFalse(IPv4.isPrivate(ip), ip) }
        XCTAssertFalse(IPv4.isPrivate(nil))
    }

    func testRouterDigParsing() {
        XCTAssertEqual(ReverseDNS.parseDig("realme-C11-2021.\n"), "realme-C11-2021")
        XCTAssertNil(ReverseDNS.parseDig(";; connection timed out; no servers could be reached\n"))
        XCTAssertNil(ReverseDNS.parseDig(""))
    }

    func testRouterSweepParsingAndKeys() {
        let out = """
        181.8.168.192.in-addr.arpa. 0\tIN\tPTR\tPixel-7a.
        206.8.168.192.in-addr.arpa. 0\tIN\tPTR\trealme-C11-2021.lan.
        ;; connection timed out; no servers could be reached
        """
        XCTAssertEqual(RouterDNS.parseAnswers(out), ["192.168.8.181": "Pixel-7a", "192.168.8.206": "realme-C11-2021"])
        XCTAssertEqual(DeviceKey.make(mac: "aa:bb:cc:dd:ee:ff", name: "x", ip: "1.2.3.4"), "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(DeviceKey.make(mac: nil, name: "Pixel-7a", ip: "1.2.3.4"), "name:pixel-7a")
        XCTAssertEqual(DeviceKey.make(mac: nil, name: nil, ip: "1.2.3.4"), "ip:1.2.3.4")
        XCTAssertTrue(MAC.isMasked("02:00:00:00:00:00"))
    }

    func testARPParsingFilters() {
        let out = """
        ? (192.168.8.1) at 94:83:c4:1:2:3 on en0 ifscope [ethernet]
        ? (192.168.8.20) at (incomplete) on en0 ifscope [ethernet]
        ? (192.168.8.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
        ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
        ? (192.168.8.30) at 1:0:5e:0:0:1 on en0 ifscope [ethernet]
        host.lan (192.168.8.42) at DA:A1:19:A:B:C on en0 ifscope [ethernet]
        """
        XCTAssertEqual(ARP.parse(out), [
            ARPEntry(ip: "192.168.8.1", mac: "94:83:c4:01:02:03", interface: "en0"),
            ARPEntry(ip: "192.168.8.42", mac: "da:a1:19:0a:0b:0c", interface: "en0"),
        ])
    }

    func testRouteParsing() {
        let out = """
           route to: default
        destination: default
            gateway: 192.168.8.1
          interface: en0
        """
        let r = RouteInfo.parse(out)
        XCTAssertEqual(r.gateway, "192.168.8.1")
        XCTAssertEqual(r.interface, "en0")
    }

    func testSweepRange() {
        let ip = IPv4.parse("10.1.2.77")!
        let wide = NetworkInfo.sweepRange(ip: ip, mask: IPv4.parse("255.255.0.0")!)
        XCTAssertEqual(IPv4.string(wide.base), "10.1.2.0")
        XCTAssertEqual(wide.prefix, 24)
        let small = NetworkInfo.sweepRange(ip: ip, mask: IPv4.parse("255.255.255.240")!)
        XCTAssertEqual(IPv4.string(small.base), "10.1.2.64")
        XCTAssertEqual(small.prefix, 28)

        let net = NetworkInfo(interface: "en0", ip: "192.168.8.5", netmask: "255.255.255.0", gateway: "192.168.8.1")
        XCTAssertEqual(net.subnetLabel, "192.168.8.0/24")
        XCTAssertEqual(net.hosts.count, 253) // .1-.254 minus ourselves
        XCTAssertTrue(net.contains("192.168.8.200"))
        XCTAssertFalse(net.contains("192.168.9.1"))
    }

    func testNaming() {
        XCTAssertEqual(DeviceNaming.cleanHost("Ashens-iPhone.local."), "Ashens-iPhone")
        XCTAssertNil(DeviceNaming.cleanHost("192.168.8.4"))
        XCTAssertEqual(DeviceNaming.cleanServiceName("5855CA1234AB@Living Room"), "Living Room")
        XCTAssertEqual(DeviceNaming.cleanServiceName("Plain@Name"), "Plain@Name")
        XCTAssertEqual(DeviceNaming.displayName(custom: " ", name: "TV", vendor: "LG", ip: "1.2.3.4"), "TV")
        XCTAssertEqual(DeviceNaming.displayName(custom: nil, name: nil, vendor: nil, ip: "1.2.3.4"), "1.2.3.4")
        XCTAssertEqual(DeviceNaming.alertText(name: nil, vendor: "Apple", ip: "192.168.8.9"), "New device joined your Wi-Fi: Apple (192.168.8.9)")
    }

    func testSymbols() {
        func sym(_ n: String? = nil, _ v: String? = nil, _ s: Set<String> = [], gw: Bool = false) -> String {
            DeviceKind.symbol(name: n, vendor: v, services: s, isGateway: gw, isSelf: false)
        }
        XCTAssertEqual(sym(gw: true), "wifi.router")
        XCTAssertEqual(sym("Ashen's iPhone"), "iphone")
        XCTAssertEqual(sym("Living-Room-TV"), "tv")
        XCTAssertEqual(sym(nil, "Canon"), "printer")
        XCTAssertEqual(sym(nil, "Espressif"), "lightbulb")
        XCTAssertEqual(sym(nil, nil, ["_googlecast._tcp"]), "tv")
        XCTAssertEqual(sym(), "questionmark.circle")
    }

    func testStoreSeedsSilentlyThenFlagsNewAndTrustClears() {
        let defaults = UserDefaults(suiteName: "DevicesTests-\(UUID())")!
        var store = DeviceStore(defaults: defaults)
        let router = ScanHit(mac: "94:83:c4:01:02:03", ip: "192.168.8.1", isGateway: true)
        let me = ScanHit(mac: "b8:27:eb:00:00:01", ip: "192.168.8.5", isSelf: true)
        let phone = ScanHit(mac: "3c:5a:b4:00:00:09", ip: "192.168.8.9", bonjourName: "Pixel")
        let tv = ScanHit(mac: "00:0d:4b:00:00:07", ip: "192.168.8.7")

        // Only self + router: permission probably pending, so still seeding.
        XCTAssertTrue(store.apply([router, me], now: Date()).isEmpty)
        XCTAssertFalse(store.seeded)
        // First scan with a real peer seeds everything silently.
        XCTAssertTrue(store.apply([router, me, phone], now: Date()).isEmpty)
        XCTAssertTrue(store.seeded)
        XCTAssertEqual(store.records[phone.mac]?.isNew, false)
        // Later scan: unknown MAC is new.
        let fresh = store.apply([router, me, phone, tv], now: Date())
        XCTAssertEqual(fresh.map(\.mac), [tv.mac])
        XCTAssertEqual(store.records[tv.mac]?.isNew, true)
        XCTAssertEqual(store.records[tv.mac]?.vendor, "Roku")

        store.setTrusted(tv.mac, true)
        XCTAssertEqual(store.records[tv.mac]?.isNew, false)
        store.rename(phone.mac, to: "  Mine ")
        XCTAssertEqual(store.records[phone.mac]?.customName, "Mine")

        // Persistence round trip, then reset.
        var again = DeviceStore(defaults: defaults)
        XCTAssertEqual(again.records.count, 4)
        XCTAssertTrue(again.seeded)
        again.reset()
        XCTAssertTrue(again.records.isEmpty)
        XCTAssertFalse(DeviceStore(defaults: defaults).seeded)
    }
}
