import Foundation

/// Internet round-trip time over HTTPS instead of ICMP: many VPNs (proxy-style tunnels) drop ping entirely,
/// and some answer TCP handshakes locally, so only request-to-first-byte on an open connection is honest.
final class InternetLatencyProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let url = URL(string: "https://1.1.1.1/cdn-cgi/trace")!
    private let lock = NSLock()
    private var metrics: [Int: URLSessionTaskMetrics] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    /// Milliseconds from request sent to first response byte (connection setup excluded), nil on failure.
    func measure() async -> Double? {
        var id = 0
        let ok: Bool = await withCheckedContinuation { cont in
            let task = session.dataTask(with: url) { _, response, error in
                cont.resume(returning: error == nil && (response as? HTTPURLResponse)?.statusCode == 200)
            }
            id = task.taskIdentifier
            task.resume()
        }
        // The delegate queue delivers metrics before the completion handler.
        let m = lock.withLock { metrics.removeValue(forKey: id) }
        guard ok, let t = m?.transactionMetrics.last, let sent = t.requestStartDate, let first = t.responseStartDate else { return nil }
        return first.timeIntervalSince(sent) * 1000
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock { self.metrics[task.taskIdentifier] = metrics }
    }
}
