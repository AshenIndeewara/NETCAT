import Foundation

/// Internet round-trip time over HTTPS instead of ICMP: many VPNs (proxy-style tunnels) drop ping entirely,
/// and some answer TCP handshakes locally, so only request-to-first-byte on an open connection is honest.
final class InternetLatencyProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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
    /// The default target uses Cloudflare's tiny trace endpoint; other hosts get a HEAD request, and any HTTP
    /// response counts (the timing is what matters, not the status).
    func measure(host: String) async -> Double? {
        let isDefault = host == LatencyTarget.default
        guard let url = URL(string: isDefault ? "https://1.1.1.1/cdn-cgi/trace" : "https://\(LatencyTarget.urlHost(host))/") else { return nil }
        var request = URLRequest(url: url)
        if !isDefault { request.httpMethod = "HEAD" }
        var id = 0
        let ok: Bool = await withCheckedContinuation { cont in
            let task = session.dataTask(with: request) { _, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode
                cont.resume(returning: error == nil && (isDefault ? status == 200 : status != nil))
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
