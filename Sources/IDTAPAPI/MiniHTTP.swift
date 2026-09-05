// The smallest HTTP/1.1 we can get away with.
//
// It exists for one reason: the OAuth callback comes back as a browser navigation to
// 127.0.0.1, so the app has to *be* a web server for a few seconds. URLSession can't
// listen, and pulling in a server framework for one request would be absurd — so this is
// NWListener plus a request-line parser. The package's tests reuse it to stand up a mock
// swara.studio, which is why it is internal rather than nested in the listener.

import Foundation
import Network

struct HTTPRequestHead {
    var method: String
    var target: String          // raw request target, e.g. "/callback?code=…&state=…"
    var headers: [String: String]   // lowercased names
    var path: String
    var query: [String: String]

    /// Parse a request head from the bytes before the blank line. Returns nil while the
    /// head is still incomplete.
    static func parse(_ data: Data) -> HTTPRequestHead? {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)) ?? data.range(of: Data("\n\n".utf8)) else { return nil }
        guard let text = String(data: data[..<separator.lowerBound], encoding: .utf8) else { return nil }
        var lines = text.split(whereSeparator: { $0 == "\r\n" || $0 == "\n" }).map(String.init)
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ").map(String.init)
        guard requestLine.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Cookie can legitimately repeat; join with "; " as a server would see it.
            if let existing = headers[name] { headers[name] = existing + "; " + value } else { headers[name] = value }
        }

        let target = requestLine[1]
        let comps = URLComponents(string: "http://local" + target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return HTTPRequestHead(method: requestLine[0].uppercased(), target: target, headers: headers,
                               path: comps?.path ?? target, query: query)
    }

    /// Byte length of the body the client says it is sending.
    var contentLength: Int { Int(headers["content-length"] ?? "") ?? 0 }
}

enum HTTPResponseBuilder {
    static let reasons: [Int: String] = [
        200: "OK", 206: "Partial Content", 400: "Bad Request", 401: "Unauthorized",
        403: "Forbidden", 404: "Not Found", 500: "Internal Server Error", 502: "Bad Gateway",
    ]

    static func response(status: Int, headers: [String: String] = [:], body: Data = Data()) -> Data {
        var head = "HTTP/1.1 \(status) \(reasons[status] ?? "Status")\r\n"
        var all = headers
        // A HEAD reply carries the length of the body it *would* have sent, so an explicit
        // Content-Length wins over the (empty) body we are actually writing.
        if all["Content-Length"] == nil { all["Content-Length"] = String(body.count) }
        all["Connection"] = "close"
        for (k, v) in all.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }

    static func html(status: Int, _ body: String) -> Data {
        response(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(body.utf8))
    }

    static func json(status: Int, _ body: Data, extraHeaders: [String: String] = [:]) -> Data {
        var h = extraHeaders
        h["Content-Type"] = "application/json"
        return response(status: status, headers: h, body: body)
    }
}

/// Read a full request (head + declared body) off one connection, then hand it to `handle`,
/// which returns the raw response bytes. One request per connection; we always close.
func serveOneRequest(on connection: NWConnection, queue: DispatchQueue,
                     handle: @escaping (HTTPRequestHead, Data, @escaping (Data) -> Void) -> Void) {
    var buffer = Data()
    func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { chunk, _, isComplete, error in
            if let chunk { buffer.append(chunk) }
            if let head = HTTPRequestHead.parse(buffer) {
                let headEnd = (buffer.range(of: Data("\r\n\r\n".utf8)) ?? buffer.range(of: Data("\n\n".utf8)))!.upperBound
                let body = buffer[headEnd...]
                if body.count >= head.contentLength || isComplete {
                    handle(head, Data(body.prefix(head.contentLength))) { response in
                        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                    }
                    return
                }
            }
            if error != nil || isComplete { connection.cancel(); return }
            receive()
        }
    }
    receive()
}
