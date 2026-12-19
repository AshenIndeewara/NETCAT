import dnssd
import Foundation

/// Who owns an IP ("Google", "Amazon AWS"), via Team Cymru's IP-to-ASN DNS zone. Free, keyless, and queried
/// through the system resolver (mDNSResponder), so it follows the VPN's DNS like everything else.
enum OwnerLookup {
    /// Blocking; call off the main thread.
    static func owner(of ip: String) -> String? {
        guard let query = originQuery(ip),
              let origin = DNSTXT.query(query).first,
              let asn = parseOrigin(origin) else { return nil }
        if let known = knownASNs[asn] { return known }
        if let cached = asnNames.withLock({ $0[asn] }) { return cached }
        let name = DNSTXT.query("AS\(asn).asn.cymru.com").first.flatMap(parseASName)
        asnNames.withLock { $0[asn] = .some(name) }
        return name
    }

    private static let asnNames = Locked<[Int: String?]>([:])

    /// `4.4.250.142.origin.asn.cymru.com` / nibble-reversed `….origin6.asn.cymru.com`.
    static func originQuery(_ ip: String) -> String? {
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, ip, &v4) == 1 {
            return ip.split(separator: ".").reversed().joined(separator: ".") + ".origin.asn.cymru.com"
        }
        guard inet_pton(AF_INET6, ip, &v6) == 1 else { return nil }
        let nibbles = withUnsafeBytes(of: v6) { $0.flatMap { [String($0 >> 4, radix: 16), String($0 & 0xF, radix: 16)] } }
        return nibbles.reversed().joined(separator: ".") + ".origin6.asn.cymru.com"
    }

    /// `"15169 | 142.250.4.0/24 | US | arin | 2012-05-24"` → 15169 (first ASN when several are listed).
    static func parseOrigin(_ txt: String) -> Int? {
        txt.split(separator: "|").first?.split(separator: " ").first.flatMap { Int($0) }
    }

    /// `"15169 | US | arin | 2000-03-30 | GOOGLE - Google LLC, US"` → "Google".
    static func parseASName(_ txt: String) -> String? {
        let fields = txt.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count >= 5 else { return nil }
        var name = fields[4]
        if let dash = name.range(of: " - ") {
            name = String(name[dash.upperBound...])
        } else if let space = name.firstIndex(of: " "), name[..<space] == name[..<space].uppercased(), name[..<space].contains("-") {
            name = String(name[name.index(after: space)...]) // "DIALOG-AS-AP Dialog Axiata PLC." → registry handle dropped
        }
        if let comma = name.range(of: ", ", options: .backwards), name[comma.upperBound...].count == 2 {
            name = String(name[..<comma.lowerBound])
        }
        let suffixes = [",", ".", " Inc", " LLC", " L.L.C", " Ltd", " Limited", " Corporation", " Corp", " Co", " PLC", " plc",
                        " GmbH", " AG", " S.A", " B.V", " Pte", " Pvt", " Private", " PJSC", " JSC"]
        while let s = suffixes.first(where: { name.hasSuffix($0) && !(name.hasSuffix(".com") && $0 == ".") }) {
            name = String(name.dropLast(s.count)).trimmingCharacters(in: .whitespaces)
        }
        if name.hasSuffix(".com") { name = String(name.dropLast(4)) }
        if name == name.uppercased(), name.count > 4 { name = name.capitalized }
        return name.isEmpty ? nil : name
    }

    /// Friendlier names for networks whose registry names read poorly ("CLOUDFLARENET", "AMAZON-02").
    static let knownASNs: [Int: String] = [
        13335: "Cloudflare", 209242: "Cloudflare", 15169: "Google", 396982: "Google Cloud", 36040: "YouTube",
        16509: "Amazon AWS", 14618: "Amazon AWS", 8075: "Microsoft", 8068: "Microsoft", 32934: "Meta",
        20940: "Akamai", 16625: "Akamai", 54113: "Fastly", 2906: "Netflix", 40027: "Netflix",
        714: "Apple", 6185: "Apple", 36459: "GitHub", 13414: "X (Twitter)", 46489: "Twitch",
        19679: "Dropbox", 14061: "DigitalOcean", 24940: "Hetzner", 16276: "OVH", 63949: "Akamai (Linode)",
        15133: "Edgio", 22822: "Edgio", 60068: "CDN77", 46606: "Unified Layer", 62041: "Telegram",
        44907: "Telegram", 11344: "Telegram", 138699: "TikTok", 396986: "ByteDance", 45102: "Alibaba Cloud",
        37963: "Alibaba Cloud", 132203: "Tencent Cloud", 13238: "Yandex", 32590: "Valve (Steam)",
        398101: "GoDaddy", 26496: "GoDaddy", 47541: "VK", 202422: "G-Core Labs", 199524: "G-Core Labs",
    ]
}

/// Minimal TXT lookup through DNSServiceQueryRecord.
enum DNSTXT {
    static func query(_ name: String, timeout: TimeInterval = 3) -> [String] {
        final class Box { var records: [String] = []; var done = false }
        let box = Box()
        var ref: DNSServiceRef?
        let err = DNSServiceQueryRecord(&ref, 0, 0, name, UInt16(kDNSServiceType_TXT), UInt16(kDNSServiceClass_IN), { _, flags, _, error, _, _, _, rdlen, rdata, _, ctx in
            guard let ctx else { return }
            let box = Unmanaged<Box>.fromOpaque(ctx).takeUnretainedValue()
            if error == kDNSServiceErr_NoError, let rdata {
                box.records += DNSTXT.parseRData(UnsafeRawBufferPointer(start: rdata, count: Int(rdlen)))
            }
            if flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 { box.done = true }
        }, Unmanaged.passUnretained(box).toOpaque())
        guard err == kDNSServiceErr_NoError, let ref else { return [] }
        defer { DNSServiceRefDeallocate(ref) }
        var pfd = pollfd(fd: DNSServiceRefSockFD(ref), events: Int16(POLLIN), revents: 0)
        let deadline = Date().addingTimeInterval(timeout)
        while !box.done {
            let ms = Int32(deadline.timeIntervalSinceNow * 1000)
            guard ms > 0, poll(&pfd, 1, ms) > 0, DNSServiceProcessResult(ref) == kDNSServiceErr_NoError else { break }
        }
        return box.records
    }

    /// TXT rdata is a run of length-prefixed strings; one record's strings are concatenated.
    static func parseRData(_ bytes: UnsafeRawBufferPointer) -> [String] {
        var out = "", i = 0
        while i < bytes.count {
            let len = Int(bytes[i]); i += 1
            guard i + len <= bytes.count else { break }
            out += String(decoding: bytes[i..<i + len], as: UTF8.self)
            i += len
        }
        return out.isEmpty ? [] : [out]
    }
}

/// Tiny lock wrapper for caches shared across the lookup queue.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R { lock.withLock { body(&value) } }
}
