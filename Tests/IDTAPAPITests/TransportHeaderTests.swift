import XCTest
@testable import IDTAPAPI

final class TransportHeaderTests: XCTestCase {
    func makeTransport(token: String? = nil) -> Transport {
        let store = MemoryTokenStore()
        let t = Transport(baseURL: URL(string: "https://swara.studio")!, tokenStore: store)
        t.token = token
        return t
    }

    func testRequestCarriesCookieAndClientHeader() {
        let req = makeTransport(token: "jwt.value.here").makeRequest("GET", path: "/session/me")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Cookie"), "sid=jwt.value.here")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-IDTAP-Client"), Transport.clientHeader)
        XCTAssertFalse(req.httpShouldHandleCookies)
        XCTAssertEqual(req.url?.absoluteString, "https://swara.studio/session/me")
    }

    func testSignedOutRequestHasNoCookie() {
        let req = makeTransport().makeRequest("GET", path: "/session/me")
        XCTAssertNil(req.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-IDTAP-Client"), Transport.clientHeader)
    }

    func testJSONEncodedQueryValues() {
        let t = makeTransport()
        let url = t.url(path: "/getAllTranscriptions", query: [
            URLQueryItem(name: "sortKey", value: JSONQuery.string("title")),
            URLQueryItem(name: "sortDir", value: JSONQuery.number(1)),
            URLQueryItem(name: "newPermissions", value: JSONQuery.bool(true)),
        ])
        // The server JSON.parses each of these, so the quotes must survive percent-encoding.
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let items = Dictionary(uniqueKeysWithValues: comps.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(items["sortKey"], "\"title\"")
        XCTAssertEqual(items["sortDir"], "1")
        XCTAssertEqual(items["newPermissions"], "true")
        XCTAssertTrue(url.absoluteString.contains("sortKey=%22title%22"))
    }

    func testSidCookieParsing() {
        XCTAssertEqual(Transport.sidCookie(inSetCookie: "sid=abc.def.ghi; Path=/; HttpOnly"), "abc.def.ghi")
        // URLSession joins several Set-Cookie lines with ", " and Expires contains a comma
        let joined = "other=1; Expires=Wed, 09 Jun 2021 10:18:14 GMT, sid=new.token; Path=/; HttpOnly; SameSite=Lax"
        XCTAssertEqual(Transport.sidCookie(inSetCookie: joined), "new.token")
        // logout clears it
        XCTAssertEqual(Transport.sidCookie(inSetCookie: "sid=; Max-Age=0; Path=/"), "")
        // an unrelated cookie whose name merely ends in "sid" must not match
        XCTAssertNil(Transport.sidCookie(inSetCookie: "notsid=xyz; Path=/"))
        XCTAssertNil(Transport.sidCookie(inSetCookie: "other=1; Path=/"))
    }
}
