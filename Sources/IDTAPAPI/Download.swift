// Streaming file download with progress and byte-range resume.
//
// Not `URLSession.downloadTask`: media here is hundreds of megabytes of opus and
// spectrogram, the server sends `no-store` (so URLSession's own resume data is useless),
// and we want to continue a half-downloaded file after the network drops on a train. So
// the bytes go straight to a `.part` file and a retry re-asks with `Range: bytes=<have>-`.
// `AsyncBytes` would work too, but iterating a 100 MB file one byte at a time is not free.

import Foundation

public enum DownloadError: Error {
    case badStatus(Int)
    case cannotWrite(String)
}

final class DownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let alreadyOnDisk: Int64
    private let progress: ((Double) -> Void)?
    private let absorb: (HTTPURLResponse) -> Void
    private var received: Int64 = 0
    private var total: Int64?
    private var status: Int = 0
    private var failure: Error?
    private let once = Once()
    private var continuation: CheckedContinuation<Int64, Error>?

    init(handle: FileHandle, alreadyOnDisk: Int64, progress: ((Double) -> Void)?,
         absorb: @escaping (HTTPURLResponse) -> Void) {
        self.handle = handle
        self.alreadyOnDisk = alreadyOnDisk
        self.progress = progress
        self.absorb = absorb
    }

    func attach(_ cont: CheckedContinuation<Int64, Error>) { continuation = cont }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            failure = IDTAPAPIError.decoding("non-HTTP response")
            completionHandler(.cancel); return
        }
        absorb(http)
        status = http.statusCode
        // 206 means the Range was honoured and expectedContentLength is the remainder;
        // 200 means the server ignored it and is resending from zero.
        if status == 200 && alreadyOnDisk > 0 {
            try? handle.truncate(atOffset: 0)
            try? handle.seek(toOffset: 0)
        }
        let expected = http.expectedContentLength
        if expected > 0 {
            total = (status == 206 ? alreadyOnDisk : 0) + expected
        }
        guard (200..<300).contains(status) else { completionHandler(.cancel); return }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do { try handle.write(contentsOf: data) } catch { failure = error; dataTask.cancel(); return }
        received += Int64(data.count)
        if let total, total > 0, let progress {
            let base = status == 206 ? alreadyOnDisk : 0
            progress(min(1.0, Double(base + received) / Double(total)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard once.claim(), let cont = continuation else { return }
        continuation = nil
        if let failure { cont.resume(throwing: failure); return }
        if let error {
            // A cancel we caused because of a bad status should report the status.
            if !(200..<300).contains(status) && status != 0 { cont.resume(throwing: DownloadError.badStatus(status)) }
            else { cont.resume(throwing: error) }
            return
        }
        guard (200..<300).contains(status) else { cont.resume(throwing: DownloadError.badStatus(status)); return }
        let base = status == 206 ? alreadyOnDisk : 0
        cont.resume(returning: base + received)
    }
}

extension Transport {
    /// Download `path` to `destination`, resuming a `<destination>.part` if one is there.
    /// Returns the total byte count written. Retries transient failures; an HTTP status
    /// error is not retried, because asking a 404 again does not make it a 200.
    @discardableResult
    public func download(path: String, to destination: URL,
                         attempts: Int = 3,
                         progress: ((Double) -> Void)? = nil) async throws -> Int64 {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("part")

        var lastError: Error?
        for attempt in 0..<max(1, attempts) {
            if !fm.fileExists(atPath: partial.path) { fm.createFile(atPath: partial.path, contents: nil) }
            let onDisk = ((try? fm.attributesOfItem(atPath: partial.path)[.size]) as? Int64) ?? 0

            var request = makeRequest("GET", path: path)
            if onDisk > 0 { request.setValue("bytes=\(onDisk)-", forHTTPHeaderField: "Range") }

            guard let handle = try? FileHandle(forWritingTo: partial) else {
                throw DownloadError.cannotWrite(partial.path)
            }
            try handle.seekToEnd()

            let delegate = DownloadDelegate(handle: handle, alreadyOnDisk: onDisk, progress: progress,
                                            absorb: { [weak self] in self?.absorbSetCookie($0) })
            let session = URLSession(configuration: Transport.downloadConfiguration(),
                                     delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }

            do {
                // Cancelling the caller's task stops the transfer; what arrived stays in the .part file.
                try Task.checkCancellation()
                let task = session.dataTask(with: request)
                let written: Int64 = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { cont in
                        delegate.attach(cont)
                        task.resume()
                    }
                } onCancel: {
                    task.cancel()
                }
                try? handle.close()
                if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
                try fm.moveItem(at: partial, to: destination)
                progress?(1.0)
                return written
            } catch {
                try? handle.close()
                lastError = error
                if case DownloadError.badStatus = error { throw error }
                if Task.isCancelled { throw CancellationError() }
                if attempt < attempts - 1 {
                    // back off; a retry storm is how you get rate-limited
                    try? await Task.sleep(nanoseconds: UInt64(200_000_000) << UInt64(attempt))
                }
            }
        }
        throw lastError ?? DownloadError.badStatus(0)
    }

    static func downloadConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 24 * 3600
        return cfg
    }
}
