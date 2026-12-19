import Foundation

/// Runs a Cloudflare latency + download + upload speed test with live delegate progress.
final class SpeedTestRunner: @unchecked Sendable {
    private static let latencyURL = URL(string: "https://speed.cloudflare.com/__down?bytes=0")!
    private static let downloadBytes: Int64 = 25_000_000
    private static let downloadURL = URL(string: "https://speed.cloudflare.com/__down?bytes=25000000")!
    private static let uploadBytes = 10_000_000
    private static let uploadURL = URL(string: "https://speed.cloudflare.com/__up")!

    private let lock = NSLock()
    private var activeSession: URLSession?
    private var isCancelled = false

    func cancel() {
        let session: URLSession? = lock.withLock {
            isCancelled = true
            let s = activeSession
            activeSession = nil
            return s
        }
        session?.invalidateAndCancel()
    }

    func run(
        onPhase: @escaping @Sendable (SpeedTestPhase) -> Void,
        onLiveUpdate: @escaping @Sendable (_ value: Double, _ progress: Double) -> Void,
        onPingReady: @escaping @Sendable (Double) -> Void,
        onDownloadReady: @escaping @Sendable (Double) -> Void
    ) async throws -> SpeedTestResult {
        try await withTaskCancellationHandler {
            onPhase(.latency)
            let pingMs = try await measureLatency(onUpdate: onLiveUpdate)
            onPingReady(pingMs)

            try checkCancelled()
            onPhase(.download)
            let downMbps = try await measureDownload(onUpdate: onLiveUpdate)
            onDownloadReady(downMbps)

            try checkCancelled()
            onPhase(.upload)
            let upMbps = try await measureUpload(onUpdate: onLiveUpdate)

            return SpeedTestResult(date: Date(), pingMs: pingMs, downloadMbps: downMbps, uploadMbps: upMbps)
        } onCancel: {
            self.cancel()
        }
    }

    private func checkCancelled() throws {
        let cancelled = lock.withLock { isCancelled }
        if cancelled || Task.isCancelled {
            throw CancellationError()
        }
    }

    private func makeConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout * 2, 60)
        return config
    }

    private func registerSession(_ session: URLSession) throws {
        let cancelled = lock.withLock { () -> Bool in
            if isCancelled { return true }
            activeSession = session
            return false
        }
        if cancelled {
            session.invalidateAndCancel()
            throw CancellationError()
        }
    }

    private func clearSession(_ session: URLSession) {
        lock.withLock {
            if activeSession === session { activeSession = nil }
        }
        session.finishTasksAndInvalidate()
    }

    private func measureLatency(onUpdate: @escaping @Sendable (Double, Double) -> Void) async throws -> Double {
        let session = URLSession(configuration: makeConfiguration(timeout: 10))
        try registerSession(session)
        defer { clearSession(session) }

        let totalSamples = 5
        var samples: [Double] = []
        samples.reserveCapacity(totalSamples)

        for i in 0..<totalSamples {
            try checkCancelled()
            var req = URLRequest(url: Self.latencyURL)
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let start = CFAbsoluteTimeGetCurrent()
            let (_, response) = try await session.data(for: req)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw SpeedTestError.httpStatus(http.statusCode)
            }
            samples.append(elapsedMs)
            let currentMedian = HealthLogic.median(samples) ?? elapsedMs
            onUpdate(currentMedian, Double(i + 1) / Double(totalSamples))
        }

        guard let result = HealthLogic.median(samples) else {
            throw SpeedTestError.noData
        }
        return result
    }

    private func measureDownload(onUpdate: @escaping @Sendable (Double, Double) -> Void) async throws -> Double {
        let delegate = TransferDelegate(expectedBytes: Self.downloadBytes, mode: .download, onUpdate: onUpdate)
        let session = URLSession(configuration: makeConfiguration(timeout: 30), delegate: delegate, delegateQueue: nil)
        try registerSession(session)
        defer { clearSession(session) }

        var req = URLRequest(url: Self.downloadURL)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return try await delegate.run(task: session.dataTask(with: req))
    }

    private func measureUpload(onUpdate: @escaping @Sendable (Double, Double) -> Void) async throws -> Double {
        let delegate = TransferDelegate(expectedBytes: Int64(Self.uploadBytes), mode: .upload, onUpdate: onUpdate)
        let session = URLSession(configuration: makeConfiguration(timeout: 30), delegate: delegate, delegateQueue: nil)
        try registerSession(session)
        defer { clearSession(session) }

        var req = URLRequest(url: Self.uploadURL)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let body = Data(count: Self.uploadBytes)
        return try await delegate.run(task: session.uploadTask(with: req, from: body))
    }
}

enum SpeedTestError: LocalizedError {
    case httpStatus(Int)
    case noData

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): "Server returned HTTP \(code)"
        case .noData: "No data received"
        }
    }
}

private final class TransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Mode { case download, upload }

    private let expectedBytes: Int64
    private let mode: Mode
    private let onUpdate: @Sendable (Double, Double) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Double, Error>?
    private var startTime: CFAbsoluteTime = 0
    private var lastReportTime: CFAbsoluteTime = 0
    private var bytesTransferred: Int64 = 0

    init(expectedBytes: Int64, mode: Mode, onUpdate: @escaping @Sendable (Double, Double) -> Void) {
        self.expectedBytes = expectedBytes
        self.mode = mode
        self.onUpdate = onUpdate
    }

    func run(task: URLSessionTask) async throws -> Double {
        try await withCheckedThrowingContinuation { cont in
            lock.withLock {
                continuation = cont
                startTime = CFAbsoluteTimeGetCurrent()
                lastReportTime = startTime
            }
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard mode == .download else { return }
        recordProgress(delta: Int64(data.count), totalOverride: nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard mode == .upload else { return }
        recordProgress(delta: bytesSent, totalOverride: totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Result<Double, Error> = lock.withLock {
            if let error {
                if (error as NSError).code == NSURLErrorCancelled {
                    return .failure(CancellationError())
                }
                return .failure(error)
            }
            if let http = task.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(SpeedTestError.httpStatus(http.statusCode))
            }
            let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - startTime)
            let bytes = bytesTransferred > 0 ? bytesTransferred : expectedBytes
            return .success(HealthLogic.mbps(bytes: bytes, seconds: elapsed))
        }

        let cont: CheckedContinuation<Double, Error>? = lock.withLock {
            let c = continuation
            continuation = nil
            return c
        }
        guard let cont else { return }
        switch result {
        case .success(let mbps):
            onUpdate(mbps, 1.0)
            cont.resume(returning: mbps)
        case .failure(let err):
            cont.resume(throwing: err)
        }
    }

    private func recordProgress(delta: Int64, totalOverride: Int64?) {
        let update: (Double, Double)? = lock.withLock {
            if let totalOverride {
                bytesTransferred = max(bytesTransferred, totalOverride)
            } else {
                bytesTransferred += delta
            }
            let now = CFAbsoluteTimeGetCurrent()
            let elapsed = now - startTime
            // Wait briefly for TCP slow-start and throttle UI updates to ~15 Hz.
            guard elapsed >= 0.12, now - lastReportTime >= 0.065 else { return nil }
            lastReportTime = now
            let mbps = HealthLogic.mbps(bytes: bytesTransferred, seconds: elapsed)
            let progress = min(1.0, Double(bytesTransferred) / Double(max(expectedBytes, 1)))
            return (mbps, progress)
        }
        if let (mbps, progress) = update {
            onUpdate(mbps, progress)
        }
    }
}
