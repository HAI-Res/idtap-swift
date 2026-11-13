// HTTP against the swara.studio WEB routes (not /api, which wants a Google ID token).
//
// Three rules the server imposes, all enforced here in one place:
//   1. Identity is the `sid` cookie, a server-signed JWT (server.ts:205-224). We keep it
//      ourselves and set the header by hand — URLSession's cookie jar is disabled so the
//      token can never leak into a WKWebView or another host.
//   2. `X-IDTAP-Client: swift/<contract version>` on every request (`Transport.clientHeader`).
//      It is the CSRF header (every mutation without it is 403) and, since contract 0.3.0,
//      what the PROP-8 write guard reads: a save from a client below 0.3.0 is refused with a
//      409 when the stored piece is not legacy-safe. Harmless on GETs, so it goes on all.
//   3. Sliding sessions: past half of the 7-day life the server re-issues the cookie on any
//      response (server.ts:213-222). Miss the `Set-Cookie` and the user is logged out
//      mid-week, so every response is scanned.

import Foundation

public struct HTTPResponseInfo: Sendable {
    public var status: Int
    public var headers: [String: String]
}

public final class Transport: @unchecked Sendable {
    /// `<client>/<contract version>`: the idtap-contract version this build implements, not
    /// the app's version (PROP-8 "Header and refusal"). Bump it with the contract version in
    /// IDTAPCoreTests' `ContractConformanceTests.contractVersion`.
    public static let clientHeader = "swift/0.3.0"

    public let baseURL: URL
    public let tokenStore: TokenStore
    /// Keychain account: one token per server, so a dev box and swara.studio coexist.
    public var account: String { baseURL.absoluteString }
    let session: URLSession

    public init(baseURL: URL, tokenStore: TokenStore, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.tokenStore = tokenStore
        self.session = session ?? Transport.makeSession()
    }

    public static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        // The server answers `no-store`; caching bytes here would only duplicate the
        // media cache we manage on disk.
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg)
    }

    public var token: String? {
        get { tokenStore.token(for: account) }
        set { tokenStore.setToken(newValue, for: account) }
    }

    public func url(path: String, query: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path.hasPrefix("/") ? String(path.dropFirst()) : path),
                                  resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        return comps.url!
    }

    public func makeRequest(_ method: String, path: String, query: [URLQueryItem] = [],
                            body: Data? = nil, extraHeaders: [String: String] = [:],
                            timeout: TimeInterval? = nil) -> URLRequest {
        var req = URLRequest(url: url(path: path, query: query))
        req.httpMethod = method
        // Some routes block on a Python job (spectrograms, melographs, audio ingest) and
        // answer only when it finishes, so they need far more than the default minute.
        if let timeout { req.timeoutInterval = timeout }
        req.httpShouldHandleCookies = false
        req.setValue(Transport.clientHeader, forHTTPHeaderField: "X-IDTAP-Client")
        if let token, !token.isEmpty { req.setValue("sid=\(token)", forHTTPHeaderField: "Cookie") }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }

    /// `sid=…` out of a (possibly comma-joined) Set-Cookie header. A JWT contains no
    /// `;`, `,` or space, so a plain scan is unambiguous even when URLSession has glued
    /// several Set-Cookie lines together around an `Expires=Wed, 09 Jun …` comma.
    /// Returns `""` for the logout/clear form (`sid=; Max-Age=0`).
    public static func sidCookie(inSetCookie raw: String) -> String? {
        var rest = Substring(raw)
        while let r = rest.range(of: "sid=") {
            // must be at a cookie boundary, not the tail of e.g. `notsid=`
            let before = r.lowerBound == rest.startIndex ? nil : rest[rest.index(before: r.lowerBound)]
            if before == nil || before == " " || before == "," || before == ";" {
                let value = rest[r.upperBound...].prefix { $0 != ";" && $0 != "," && $0 != " " }
                return String(value)
            }
            rest = rest[r.upperBound...]
        }
        return nil
    }

    /// Apply a sliding-session re-issue (or a logout clear) from a response.
    public func absorbSetCookie(_ response: HTTPURLResponse) {
        guard let raw = response.value(forHTTPHeaderField: "Set-Cookie") else { return }
        guard let sid = Transport.sidCookie(inSetCookie: raw) else { return }
        token = sid.isEmpty ? nil : sid
    }

    @discardableResult
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw IDTAPAPIError.decoding("non-HTTP response from \(request.url?.absoluteString ?? "?")")
        }
        absorbSetCookie(http)
        return (data, http)
    }

    /// Send and turn a non-2xx into an error. 401 becomes `.notSignedIn` so the UI can
    /// route the user back to sign-in instead of showing a status code.
    public func sendExpectingOK(_ request: URLRequest) async throws -> Data {
        let (data, http) = try await send(request)
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw IDTAPAPIError.notSignedIn }
            if let refusal = IDTAPAPIError.writeGuard(status: http.statusCode, body: data) { throw refusal }
            let body = String(data: data.prefix(512), encoding: .utf8) ?? ""
            throw IDTAPAPIError.http(http.statusCode, body)
        }
        return data
    }

    public func get(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        try await sendExpectingOK(makeRequest("GET", path: path, query: query))
    }

    public func postJSON(_ path: String, body: Data, timeout: TimeInterval? = nil) async throws -> Data {
        try await sendExpectingOK(makeRequest("POST", path: path, body: body, timeout: timeout))
    }

    /// DELETE with a JSON body. Unusual, but the server reads `req.body._id` on
    /// `/oneTranscription` and `req.body.uniqueId` on `/deleteDisplaySettings`, so the body
    /// is not optional there.
    public func deleteJSON(_ path: String, body: Data) async throws -> Data {
        try await sendExpectingOK(makeRequest("DELETE", path: path, body: body))
    }

    /// Content-Length via HEAD, for deciding whether a cached file is complete.
    public func contentLength(path: String) async throws -> Int64? {
        let (_, http) = try await send(makeRequest("HEAD", path: path))
        guard (200..<300).contains(http.statusCode) else { return nil }
        guard let s = http.value(forHTTPHeaderField: "Content-Length") else { return nil }
        return Int64(s)
    }
}

/// The server reads `sortKey`/`sortDir`/`newPermissions` with `JSON.parse`, so the query
/// values are JSON literals — `"title"` with the quotes, `true` without. Pick the literal by
/// what the server COMPARES against after parsing, not by what the value looks like:
/// `sortDir` is compared to the string `'1'`, so it goes as `"1"`, quotes included.
public enum JSONQuery {
    public static func string(_ s: String) -> String { "\"\(s)\"" }
    public static func number(_ n: Int) -> String { String(n) }
    public static func bool(_ b: Bool) -> String { b ? "true" : "false" }
}
