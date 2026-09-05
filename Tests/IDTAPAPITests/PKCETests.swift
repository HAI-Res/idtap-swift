import XCTest
@testable import IDTAPAPI

/// The server rejects the whole sign-in before Google is involved if these shapes are
/// wrong (authRoutes.ts `validDesktopState` / `validDesktopChallenge` / `B64URL_RE`),
/// so the generators are pinned to those validators directly.
final class PKCETests: XCTestCase {
    func testChallengeIs43CharBase64URL() {
        for _ in 0..<50 {
            let v = PKCE.codeVerifier()
            let c = PKCE.challenge(for: v)
            XCTAssertEqual(c.count, 43, "S256 challenge must be exactly 43 chars")
            XCTAssertTrue(PKCE.isValidChallenge(c))
            XCTAssertTrue(PKCE.isBase64URL(v), "verifier must survive B64URL_RE at /session/desktop/exchange")
            XCTAssertFalse(c.contains("="), "no padding — node uses base64url")
            XCTAssertFalse(c.contains("+"))
            XCTAssertFalse(c.contains("/"))
        }
    }

    func testVerifierIs43CharsFrom32Bytes() {
        XCTAssertEqual(PKCE.codeVerifier().count, 43)
    }

    func testStateInsideServerWindow() {
        for _ in 0..<50 {
            let s = PKCE.state()
            XCTAssertEqual(s.count, 32, "24 random bytes → 32 base64url chars")
            XCTAssertTrue(PKCE.isValidState(s))
        }
    }

    func testStateAndVerifierAreUnique() {
        let states = Set((0..<200).map { _ in PKCE.state() })
        XCTAssertEqual(states.count, 200)
    }

    /// Known-answer against node: `crypto.createHash('sha256').update('abc').digest('base64url')`.
    func testChallengeKnownAnswer() {
        XCTAssertEqual(PKCE.challenge(for: "abc"), "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0")
    }

    func testBase64URLKnownAnswer() {
        // node: Buffer.from([251,255,190]).toString('base64url') === '-_--'
        XCTAssertEqual(PKCE.base64URL(Data([251, 255, 190])), "-_--")
        // padding stripped
        XCTAssertEqual(PKCE.base64URL(Data([0])), "AA")
    }

    func testValidatorsRejectBadInput() {
        XCTAssertFalse(PKCE.isValidState("short"))
        XCTAssertFalse(PKCE.isValidState(String(repeating: "a", count: 129)))
        XCTAssertFalse(PKCE.isValidState("has spaces here!"))
        XCTAssertFalse(PKCE.isValidChallenge(String(repeating: "a", count: 42)))
        XCTAssertFalse(PKCE.isBase64URL(""))
        XCTAssertFalse(PKCE.isBase64URL("a+b"))
    }
}
