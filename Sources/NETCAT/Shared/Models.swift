import Foundation

/// Bytes moved to/from one remote host by one process since the previous traffic sample.
struct TrafficDelta: Hashable, Sendable {
    var host: String        // remote IP
    var hostName: String?   // reverse-DNS name if resolved
    var process: String
    var bytesIn: UInt64
    var bytesOut: UInt64
}
