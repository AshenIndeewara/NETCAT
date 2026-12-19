import Darwin
import Foundation

/// Learns website names by reading the server name (SNI) that every HTTPS connection sends in clear text in its
/// first packet. A kernel BPF filter passes only outgoing TCP to port 443, and only the ClientHello is parsed;
/// page contents are never looked at. Needs read access to /dev/bpf* (see `BPFHelper`).
final class SNISniffer: @unchecked Sendable {
    enum StartError: Error { case noPermission, noDevice, setupFailed(String) }

    private let onDomain: @Sendable (_ ip: String, _ domain: String) -> Void
    /// Per-run stop flag; the reader thread owns and closes its fd, waking at least once a second to check it.
    private var stopFlag: Locked<Bool>?
    private(set) var interface: String?

    init(onDomain: @escaping @Sendable (_ ip: String, _ domain: String) -> Void) { self.onDomain = onDomain }

    deinit { stop() }

    func start(interface name: String) throws {
        stop()
        let fd = try Self.openDevice()
        do {
            try Self.configure(fd, interface: name)
        } catch {
            close(fd)
            throw error
        }
        var dlt: UInt32 = 0
        _ = ioctl(fd, BPF.BIOCGDLT, &dlt)
        let linkLen = dlt == 1 ? 14 : 4 // DLT_EN10MB vs DLT_NULL (utun, loopback)
        do {
            try Self.setFilter(fd, linkLen: linkLen)
        } catch {
            close(fd)
            throw error
        }
        let flag = Locked(false), onDomain = onDomain
        stopFlag = flag
        interface = name
        let t = Thread {
            Self.readLoop(fd: fd, linkLen: linkLen, stop: flag, onDomain: onDomain)
            close(fd)
        }
        t.name = "NETCAT SNI"
        t.qualityOfService = .utility
        t.start()
    }

    func stop() {
        stopFlag?.withLock { $0 = true }
        stopFlag = nil
        interface = nil
    }

    var isRunning: Bool { stopFlag != nil }

    // MARK: - Device setup

    private static func openDevice() throws -> Int32 {
        var sawPermissionError = false
        for i in 0..<256 {
            let fd = open("/dev/bpf\(i)", O_RDONLY)
            if fd >= 0 { return fd }
            if errno == ENOENT { break }
            if errno == EACCES || errno == EPERM { sawPermissionError = true }
        }
        throw sawPermissionError ? StartError.noPermission : StartError.noDevice
    }

    private static func configure(_ fd: Int32, interface: String) throws {
        var size: UInt32 = 1 << 16
        guard ioctl(fd, BPF.BIOCSBLEN, &size) == 0 else { throw StartError.setupFailed("buffer") }
        var req = ifreq()
        withUnsafeMutableBytes(of: &req.ifr_name) { buf in
            let bytes = Array(interface.utf8.prefix(buf.count - 1))
            buf.copyBytes(from: bytes)
        }
        guard ioctl(fd, BPF.BIOCSETIF, &req) == 0 else { throw StartError.setupFailed("interface \(interface)") }
        var on: UInt32 = 1
        _ = ioctl(fd, BPF.BIOCIMMEDIATE, &on)
        // Read timeout so the loop can notice stop() even on an idle link.
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = ioctl(fd, BPF.BIOCSRTIMEOUT, &timeout)
    }

    private static func setFilter(_ fd: Int32, linkLen: Int) throws {
        var program = BPF.httpsOutboundFilter(linkLen: UInt32(linkLen))
        try program.withUnsafeMutableBufferPointer { insns in
            var prog = bpf_program(bf_len: UInt32(insns.count), bf_insns: insns.baseAddress)
            guard ioctl(fd, BPF.BIOCSETF, &prog) == 0 else { throw StartError.setupFailed("filter") }
        }
    }

    // MARK: - Capture loop

    private static func readLoop(fd: Int32, linkLen: Int, stop: Locked<Bool>, onDomain: @Sendable (String, String) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var assembler = ClientHelloAssembler()
        while !stop.withLock({ $0 }) {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR { continue } else { break } }
            var offset = 0
            buffer.withUnsafeBytes { raw in
                while offset + 18 <= n { // sizeof(bpf_hdr) on 64-bit is 20 incl. padding; header fields fit in 18
                    let caplen = Int(raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt32.self))
                    let hdrlen = Int(raw.loadUnaligned(fromByteOffset: offset + 16, as: UInt16.self))
                    let start = offset + hdrlen
                    guard caplen > 0, start + caplen <= n else { break }
                    if let pkt = TCPPacket.parse(UnsafeRawBufferPointer(rebasing: raw[start..<start + caplen]), linkLen: linkLen),
                       let domain = assembler.feed(pkt) {
                        onDomain(pkt.dstIP, domain)
                    }
                    offset += (hdrlen + caplen + 3) & ~3 // BPF_WORDALIGN
                }
            }
        }
    }
}

// MARK: - Pure parsing (tested)

struct TCPPacket: Equatable {
    var srcIP: String, dstIP: String
    var srcPort: UInt16, dstPort: UInt16
    var seq: UInt32
    var payload: [UInt8]

    var flow: String { "\(srcIP):\(srcPort)>\(dstIP):\(dstPort)" }

    static func parse(_ b: UnsafeRawBufferPointer, linkLen: Int) -> TCPPacket? {
        func u8(_ i: Int) -> Int { Int(b[i]) }
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        guard b.count > linkLen + 20 else { return nil }
        let ip = linkLen
        let version = u8(ip) >> 4
        var tcp = 0, end = b.count, src = "", dst = ""
        if version == 4 {
            let ihl = (u8(ip) & 0xF) * 4
            guard u8(ip + 9) == 6, ihl >= 20 else { return nil }
            end = min(b.count, ip + u16(ip + 2))
            tcp = ip + ihl
            src = (0..<4).map { String(b[ip + 12 + $0]) }.joined(separator: ".")
            dst = (0..<4).map { String(b[ip + 16 + $0]) }.joined(separator: ".")
        } else if version == 6 {
            guard b.count > ip + 40, u8(ip + 6) == 6 else { return nil }
            end = min(b.count, ip + 40 + u16(ip + 4))
            tcp = ip + 40
            src = ipv6String(b, at: ip + 8)
            dst = ipv6String(b, at: ip + 24)
        } else {
            return nil
        }
        guard tcp + 20 <= end else { return nil }
        let dataOffset = (u8(tcp + 12) >> 4) * 4
        let payloadStart = tcp + dataOffset
        guard dataOffset >= 20, payloadStart <= end else { return nil }
        let seq = UInt32(u16(tcp + 4)) << 16 | UInt32(u16(tcp + 6))
        return TCPPacket(srcIP: src, dstIP: dst, srcPort: UInt16(u16(tcp)), dstPort: UInt16(u16(tcp + 2)), seq: seq,
                         payload: Array(b[payloadStart..<end]))
    }

    private static func ipv6String(_ b: UnsafeRawBufferPointer, at i: Int) -> String {
        var addr = in6_addr()
        withUnsafeMutableBytes(of: &addr) { $0.copyBytes(from: b[i..<i + 16]) }
        var out = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return inet_ntop(AF_INET6, &addr, &out, socklen_t(out.count)).map { String(cString: $0) } ?? ""
    }
}

/// Collects a ClientHello that may span a few TCP segments (big post-quantum key shares), then reads its SNI.
struct ClientHelloAssembler {
    private struct Pending { var data: [UInt8]; var nextSeq: UInt32; var needed: Int; var segments: Int }
    private var pending: [String: Pending] = [:]

    mutating func feed(_ p: TCPPacket) -> String? {
        guard !p.payload.isEmpty else { return nil }
        if var cur = pending[p.flow] {
            guard p.seq == cur.nextSeq else { return nil } // retransmit / out of order: wait for the right one
            cur.data += p.payload
            cur.nextSeq &+= UInt32(p.payload.count)
            cur.segments += 1
            if cur.data.count >= cur.needed || cur.segments >= 4 {
                pending[p.flow] = nil
                return TLS.serverName(inClientHello: cur.data)
            }
            pending[p.flow] = cur
            return nil
        }
        // TLS handshake record (0x16 0x03 ..) carrying a ClientHello (type 1).
        guard p.payload.count >= 6, p.payload[0] == 0x16, p.payload[1] == 0x03, p.payload[5] == 0x01 else { return nil }
        let needed = 5 + (Int(p.payload[3]) << 8 | Int(p.payload[4]))
        if p.payload.count >= needed { return TLS.serverName(inClientHello: p.payload) }
        if pending.count > 256 { pending.removeAll() } // shortcut: drop half-seen hellos under churn; next connection retries
        pending[p.flow] = Pending(data: p.payload, nextSeq: p.seq &+ UInt32(p.payload.count), needed: needed, segments: 1)
        // Some names fit in the first segment even when the hello doesn't.
        return nil
    }
}

enum TLS {
    /// Server name from a TLS record containing a ClientHello. Bounds-checked: input comes off the wire.
    static func serverName(inClientHello r: [UInt8]) -> String? {
        var i = 5 + 4 + 2 + 32 // record header, handshake header, version, random
        func u8() -> Int? { guard i < r.count else { return nil }; defer { i += 1 }; return Int(r[i]) }
        func u16() -> Int? { guard i + 1 < r.count else { return nil }; defer { i += 2 }; return Int(r[i]) << 8 | Int(r[i + 1]) }
        guard r.count > i, let sid = u8() else { return nil }
        i += sid
        guard let suites = u16() else { return nil }
        i += suites
        guard let comp = u8() else { return nil }
        i += comp
        guard let extTotal = u16() else { return nil }
        let extEnd = min(r.count, i + extTotal)
        while i + 4 <= extEnd {
            guard let type = u16(), let len = u16() else { return nil }
            if type == 0 { // server_name
                i += 2 // list length
                guard u8() == 0, let nameLen = u16(), i + nameLen <= r.count, nameLen > 0 else { return nil }
                let name = String(decoding: r[i..<i + nameLen], as: UTF8.self).lowercased()
                return name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }) ? name : nil
            }
            i += len
        }
        return nil
    }
}

// MARK: - BPF constants (the ioctl macros don't import into Swift)

enum BPF {
    private static func ioc(_ dir: UInt, _ num: UInt, _ len: Int) -> UInt { dir | (UInt(len) & 0x1FFF) << 16 | UInt(UInt8(ascii: "B")) << 8 | num }
    private static let IN: UInt = 0x8000_0000, OUT: UInt = 0x4000_0000
    static let BIOCSBLEN = ioc(IN | OUT, 102, 4)
    static let BIOCSETF = ioc(IN, 103, MemoryLayout<bpf_program>.size)
    static let BIOCGDLT = ioc(OUT, 106, 4)
    static let BIOCSETIF = ioc(IN, 108, MemoryLayout<ifreq>.size)
    static let BIOCSRTIMEOUT = ioc(IN, 109, MemoryLayout<timeval>.size)
    static let BIOCIMMEDIATE = ioc(IN, 112, 4)

    /// Accept only IPv4/IPv6 TCP packets to port 443 (non-fragmented), truncated to 4 KB.
    static func httpsOutboundFilter(linkLen L: UInt32) -> [bpf_insn] {
        func s(_ code: Int32, _ k: UInt32) -> bpf_insn { bpf_insn(code: UInt16(code), jt: 0, jf: 0, k: k) }
        func j(_ code: Int32, _ k: UInt32, _ jt: UInt8, _ jf: UInt8) -> bpf_insn { bpf_insn(code: UInt16(code), jt: jt, jf: jf, k: k) }
        let LDB_ABS: Int32 = 0x30, LDH_ABS: Int32 = 0x28, LDH_IND: Int32 = 0x48, LDX_MSH: Int32 = 0xB1
        let AND_K: Int32 = 0x54, JEQ_K: Int32 = 0x15, JSET_K: Int32 = 0x45, RET_K: Int32 = 0x06
        return [
            s(LDB_ABS, L),               // 0  A = first IP byte
            s(AND_K, 0xF0),              // 1  version nibble
            j(JEQ_K, 0x40, 0, 7),        // 2  IPv4? else → 10
            s(LDB_ABS, L + 9),           // 3  protocol
            j(JEQ_K, 6, 0, 11),          // 4  TCP? else reject
            s(LDH_ABS, L + 6),           // 5  flags/fragment offset
            j(JSET_K, 0x1FFF, 9, 0),     // 6  fragment → reject
            s(LDX_MSH, L),               // 7  X = IP header length
            s(LDH_IND, L + 2),           // 8  TCP destination port
            j(JEQ_K, 443, 5, 6),         // 9  443 → accept else reject
            j(JEQ_K, 0x60, 0, 5),        // 10 IPv6? else reject
            s(LDB_ABS, L + 6),           // 11 next header
            j(JEQ_K, 6, 0, 3),           // 12 TCP? else reject
            s(LDH_ABS, L + 42),          // 13 TCP destination port
            j(JEQ_K, 443, 0, 1),         // 14 443 → accept else reject
            s(RET_K, 4096),              // 15 accept
            s(RET_K, 0),                 // 16 reject
        ]
    }
}
