// Multipart/form-data, streamed from disk.
//
// URLSession has no multipart builder, and the obvious implementation — concatenate the
// parts into a `Data` and hand it to `httpBody` — reads the whole recording into memory.
// A concert upload is hundreds of megabytes; on an iPad that is a termination, not a slow
// path. So the envelope is written to a temp file around the payload and sent with
// `uploadTask(with:fromFile:)`, which streams it.

import Foundation

final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: ((Double) -> Void)?
    private let absorb: (HTTPURLResponse) -> Void
    private var received = Data()
    private var status = 0
    private let once = Once()
    private var continuation: CheckedContinuation<(Data, Int), Error>?

    init(progress: ((Double) -> Void)?, absorb: @escaping (HTTPURLResponse) -> Void) {
        self.progress = progress
        self.absorb = absorb
    }

    func attach(_ cont: CheckedContinuation<(Data, Int), Error>) { continuation = cont }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        progress?(min(1.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            status = http.statusCode
            absorb(http)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        received.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard once.claim(), let cont = continuation else { return }
        continuation = nil
        if let error { cont.resume(throwing: error) } else { cont.resume(returning: (received, status)) }
    }
}

extension Transport {
    /// POST one file plus some plain text fields as multipart/form-data.
    public func uploadMultipart(path: String,
                                fileURL: URL,
                                fieldName: String,
                                fileName: String,
                                mimeType: String,
                                fields: [String: String],
                                timeout: TimeInterval,
                                progress: ((Double) -> Void)? = nil) async throws -> Data {
        let boundary = "idtap-\(UUID().uuidString)"
        let envelope = try Transport.writeMultipartEnvelope(fileURL: fileURL, fieldName: fieldName,
                                                            fileName: fileName, mimeType: mimeType,
                                                            fields: fields, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: envelope) }

        var request = makeRequest("POST", path: path, timeout: timeout)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let delegate = UploadProgressDelegate(progress: progress,
                                              absorb: { [weak self] in self?.absorbSetCookie($0) })
        let config = Transport.downloadConfiguration()
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 3600)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, status): (Data, Int) = try await withCheckedThrowingContinuation { cont in
            delegate.attach(cont)
            session.uploadTask(with: request, fromFile: envelope).resume()
        }
        guard (200..<300).contains(status) else {
            if status == 401 { throw IDTAPAPIError.notSignedIn }
            throw IDTAPAPIError.http(status, String(data: data.prefix(512), encoding: .utf8) ?? "")
        }
        return data
    }

    /// Write `<fields><file headers><file bytes><closing boundary>` to a temp file, copying
    /// the payload in chunks so peak memory is one chunk rather than the whole recording.
    static func writeMultipartEnvelope(fileURL: URL, fieldName: String, fileName: String,
                                       mimeType: String, fields: [String: String],
                                       boundary: String) throws -> URL {
        let envelope = FileManager.default.temporaryDirectory
            .appendingPathComponent("idtap-upload-\(UUID().uuidString).multipart")
        guard FileManager.default.createFile(atPath: envelope.path, contents: nil) else {
            throw UploadError.fileUnreadable(envelope.path)
        }
        let out = try FileHandle(forWritingTo: envelope)
        defer { try? out.close() }

        var head = ""
        // Sorted so the request is reproducible, which is the difference between a test that
        // asserts on the body and one that asserts on the body most of the time.
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            head += "--\(boundary)\r\n"
            head += "Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n"
            head += "\(value)\r\n"
        }
        head += "--\(boundary)\r\n"
        head += "Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(fileName)\"\r\n"
        head += "Content-Type: \(mimeType)\r\n\r\n"
        try out.write(contentsOf: Data(head.utf8))

        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        while true {
            let chunk = try input.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            try out.write(contentsOf: chunk)
        }
        try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        return envelope
    }
}
