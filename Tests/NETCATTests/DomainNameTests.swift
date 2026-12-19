import XCTest
@testable import NETCAT

final class DomainNameTests: XCTestCase {
    func testOwnerParsing() {
        XCTAssertEqual(OwnerLookup.parseOrigin("15169 | 142.250.4.0/24 | US | arin | 2012-05-24"), 15169)
        XCTAssertEqual(OwnerLookup.parseOrigin("13335 209242 | 104.16.0.0/13 | US | arin | 2014-03-28"), 13335)
        XCTAssertEqual(OwnerLookup.parseASName("15169 | US | arin | 2000-03-30 | GOOGLE - Google LLC, US"), "Google")
        XCTAssertEqual(OwnerLookup.parseASName("38229 | LK | apnic | 2006-01-01 | DIALOG-AS-AP Dialog Axiata PLC., LK"), "Dialog Axiata")
        XCTAssertEqual(OwnerLookup.parseASName("16509 | US | arin | 2000-05-04 | AMAZON-02 - Amazon.com, Inc., US"), "Amazon")
        XCTAssertNil(OwnerLookup.parseASName("garbage"))
    }

    func testOriginQueryNames() {
        XCTAssertEqual(OwnerLookup.originQuery("142.250.4.100"), "100.4.250.142.origin.asn.cymru.com")
        XCTAssertEqual(OwnerLookup.originQuery("2001:db8::1"),
                       "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.b.d.0.1.0.0.2.origin6.asn.cymru.com")
        XCTAssertNil(OwnerLookup.originQuery("not-an-ip"))
    }

    func testTXTRData() {
        let bytes: [UInt8] = [5] + Array("hello".utf8) + [3] + Array("abc".utf8)
        XCTAssertEqual(bytes.withUnsafeBytes { DNSTXT.parseRData($0) }, ["helloabc"])
        XCTAssertEqual([UInt8]([9, 1, 2]).withUnsafeBytes { DNSTXT.parseRData($0) }, []) // truncated length
    }

    func testSNIFromSingleAndSplitPackets() throws {
        let hello = Self.clientHello(name: "www.youtube.com")
        XCTAssertEqual(TLS.serverName(inClientHello: hello), "www.youtube.com")
        XCTAssertNil(TLS.serverName(inClientHello: Array(hello.prefix(40))))

        let whole = try XCTUnwrap(Self.ipv4Packet(payload: hello, seq: 1000).withUnsafeBytes { TCPPacket.parse($0, linkLen: 4) })
        XCTAssertEqual(whole.dstIP, "142.250.4.100")
        XCTAssertEqual(whole.dstPort, 443)
        var a = ClientHelloAssembler()
        XCTAssertEqual(a.feed(whole), "www.youtube.com")

        // Split across two segments; a retransmitted first segment in between is ignored.
        let first = try XCTUnwrap(Self.ipv4Packet(payload: Array(hello[..<30]), seq: 1000).withUnsafeBytes { TCPPacket.parse($0, linkLen: 4) })
        let second = try XCTUnwrap(Self.ipv4Packet(payload: Array(hello[30...]), seq: 1030).withUnsafeBytes { TCPPacket.parse($0, linkLen: 4) })
        var b = ClientHelloAssembler()
        XCTAssertNil(b.feed(first))
        XCTAssertNil(b.feed(first))
        XCTAssertEqual(b.feed(second), "www.youtube.com")

        // Wi-Fi/Ethernet capture (no VPN): 14-byte Ethernet header instead of utun's 4-byte family header.
        let ethernet = [UInt8](repeating: 0xAA, count: 12) + [0x08, 0x00] + Self.ipv4Packet(payload: hello, seq: 1).dropFirst(4)
        let onWiFi = try XCTUnwrap(ethernet.withUnsafeBytes { TCPPacket.parse($0, linkLen: 14) })
        var c = ClientHelloAssembler()
        XCTAssertEqual(c.feed(onWiFi), "www.youtube.com")

        // Ordinary application data is ignored.
        let data = try XCTUnwrap(Self.ipv4Packet(payload: [0x17, 0x03, 0x03, 0, 4, 1, 2, 3, 4], seq: 5).withUnsafeBytes { TCPPacket.parse($0, linkLen: 4) })
        XCTAssertNil(b.feed(data))
    }

    func testGrouping() {
        let now = Date()
        var g1 = HostStat(ip: "1.1.1.1", firstSeen: now, lastSeen: now); g1.owner = "Google"; g1.domain = "rr1.googlevideo.com"; g1.bytesIn = 10
        var g2 = HostStat(ip: "2.2.2.2", firstSeen: now, lastSeen: now); g2.owner = "Google"; g2.domain = "rr2.googlevideo.com"; g2.bytesIn = 5
        var x = HostStat(ip: "3.3.3.3", firstSeen: now, lastSeen: now); x.bytesIn = 1
        let byCompany = TrafficItem.grouped([g1, g2, x], by: .company)
        XCTAssertEqual(Set(byCompany.map(\.title)), ["Google", "3.3.3.3"])
        XCTAssertEqual(byCompany.first { $0.title == "Google" }?.bytesIn, 15)
        XCTAssertEqual(TrafficItem.grouped([g1, g2, x], by: .site).first { !$0.members.isEmpty }?.title, "googlevideo.com")
        XCTAssertEqual(TrafficItem.grouped([g1], by: .none).first?.title, "rr1.googlevideo.com")
    }

    // MARK: - Fixtures

    static func clientHello(name: String) -> [UInt8] {
        let n = Array(name.utf8)
        let sni: [UInt8] = [0, 0] + be16(n.count + 5) + be16(n.count + 3) + [0] + be16(n.count) + n
        let ext: [UInt8] = [0x00, 0x0B, 0x00, 0x02, 0x01, 0x00] + sni // ec_point_formats first, then server_name
        let body: [UInt8] = [3, 3] + [UInt8](repeating: 7, count: 32) + [0] + be16(2) + [0x13, 0x01] + [1, 0] + be16(ext.count) + ext
        let handshake: [UInt8] = [1, 0] + be16(body.count) + body
        return [0x16, 3, 1] + be16(handshake.count) + handshake
    }

    static func ipv4Packet(payload: [UInt8], seq: UInt32) -> [UInt8] {
        let total = 20 + 20 + payload.count
        let ip: [UInt8] = [0x45, 0] + be16(total) + [0, 0, 0x40, 0, 64, 6, 0, 0, 10, 0, 0, 2, 142, 250, 4, 100]
        let seqBytes: [UInt8] = [UInt8(seq >> 24), UInt8(seq >> 16 & 0xFF), UInt8(seq >> 8 & 0xFF), UInt8(seq & 0xFF)]
        let tcp: [UInt8] = be16(50000) + be16(443) + seqBytes + [0, 0, 0, 0, 0x50, 0x18, 0xFF, 0xFF, 0, 0, 0, 0]
        return [2, 0, 0, 0] + ip + tcp + payload
    }

    static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
}
