import XCTest
@testable import IDTAPAPI

/// Drives the listener with a real socket the way the system browser would. Nothing here
/// talks to swara.studio; the "browser" is URLSession hitting 127.0.0.1.
final class LoopbackListenerTests: XCTestCase {
    /// Plain GET that tolerates non-2xx, since the mismatch case is deliberately a 400.
    func hit(port: UInt16, path: String) async throws -> (Int, String) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = "GET"
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: req)
        return ((response as! HTTPURLResponse).statusCode, String(data: data, encoding: .utf8) ?? "")
    }

    func testCallbackWithMatchingStateResolvesWithCode() async throws {
        let state = PKCE.state()
        let listener = LoopbackAuthListener(expectedState: state)
        let port = try await listener.start()
        XCTAssertGreaterThan(port, 0)

        async let waited = listener.waitForCallback(timeout: 10)
        // give the accept loop a beat, then act as the redirected browser
        let hit = Task { try await self.hit(port: port, path: "/callback?code=abc&state=\(state)") }

        let callback = try await waited
        XCTAssertEqual(callback.code, "abc")
        callback.complete(success: true)

        let (status, body) = try await hit.value
        XCTAssertEqual(status, 200)
        XCTAssertTrue(body.contains("You can close this tab"), body)
    }

    func testWrongStateIs400AndListenerKeepsWaiting() async throws {
        let state = PKCE.state()
        let listener = LoopbackAuthListener(expectedState: state)
        let port = try await listener.start()

        async let waited = listener.waitForCallback(timeout: 10)

        // A port-scanning page, or a stale tab from an earlier attempt.
        let (badStatus, badBody) = try await hit(port: port, path: "/callback?code=zzz&state=notmine")
        XCTAssertEqual(badStatus, 400)
        XCTAssertTrue(badBody.contains("State mismatch"), badBody)

        // ...and the real redirect still lands.
        let hit2 = Task { try await self.hit(port: port, path: "/callback?code=real&state=\(state)") }
        let callback = try await waited
        XCTAssertEqual(callback.code, "real")
        callback.complete(success: true)
        _ = try await hit2.value
    }

    func testUnknownPathIs404AndListenerKeepsWaiting() async throws {
        let state = PKCE.state()
        let listener = LoopbackAuthListener(expectedState: state)
        let port = try await listener.start()
        async let waited = listener.waitForCallback(timeout: 10)

        let (status, _) = try await hit(port: port, path: "/favicon.ico")
        XCTAssertEqual(status, 404)

        let hit2 = Task { try await self.hit(port: port, path: "/callback?code=real&state=\(state)") }
        let callback = try await waited
        XCTAssertEqual(callback.code, "real")
        callback.complete(success: false)
        let (failStatus, failBody) = try await hit2.value
        XCTAssertEqual(failStatus, 502, "a failed exchange must tell the user in the tab")
        XCTAssertTrue(failBody.contains("Sign-in failed"), failBody)
    }

    /// The redirect is fast: the browser can reach /callback before the app has entered
    /// waitForCallback. A result with nobody waiting must be held, not dropped.
    func testCallbackArrivingBeforeTheWaitIsNotLost() async throws {
        let state = PKCE.state()
        let listener = LoopbackAuthListener(expectedState: state)
        let port = try await listener.start()

        let hit = Task { try await self.hit(port: port, path: "/callback?code=early&state=\(state)") }
        // let the request land before anyone is waiting
        try await Task.sleep(nanoseconds: 300_000_000)

        let callback = try await listener.waitForCallback(timeout: 10)
        XCTAssertEqual(callback.code, "early")
        callback.complete(success: true)
        let (status, _) = try await hit.value
        XCTAssertEqual(status, 200)
    }

    func testTimeoutEndsTheWait() async throws {
        let listener = LoopbackAuthListener(expectedState: PKCE.state())
        _ = try await listener.start()
        do {
            _ = try await listener.waitForCallback(timeout: 0.2)
            XCTFail("expected a timeout")
        } catch let error as LoopbackError {
            XCTAssertEqual(error, .timedOut)
        }
    }

    func testCancelEndsTheWait() async throws {
        let listener = LoopbackAuthListener(expectedState: PKCE.state())
        _ = try await listener.start()
        let waiting = Task { try await listener.waitForCallback(timeout: 30) }
        // cancel from the outside, as the UI would when the user closes the sheet
        try await Task.sleep(nanoseconds: 100_000_000)
        listener.cancel()
        do {
            _ = try await waiting.value
            XCTFail("expected cancellation")
        } catch let error as LoopbackError {
            XCTAssertEqual(error, .cancelled)
        }
    }

    /// The app's Cancel button cancels the sign-in task; that must end the wait now, not
    /// after the five-minute timeout, and close the port.
    func testCancellingTheTaskEndsTheWait() async throws {
        let listener = LoopbackAuthListener(expectedState: PKCE.state())
        let port = try await listener.start()
        let waiting = Task { try await listener.waitForCallback(timeout: 60) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let started = Date()
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("expected the wait to end with .cancelled")
        } catch let error as LoopbackError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        // The port is closed: a late browser redirect finds nobody.
        try await Task.sleep(nanoseconds: 200_000_000)
        do {
            _ = try await hit(port: port, path: "/callback?code=late&state=x")
            XCTFail("listener should be closed after cancel")
        } catch {}
    }

    func testEachListenerGetsItsOwnPort() async throws {
        let a = LoopbackAuthListener(expectedState: PKCE.state())
        let b = LoopbackAuthListener(expectedState: PKCE.state())
        let pa = try await a.start(), pb = try await b.start()
        XCTAssertNotEqual(pa, pb)
        a.cancel(); b.cancel()
    }
}
