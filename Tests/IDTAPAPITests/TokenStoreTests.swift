import XCTest
@testable import IDTAPAPI

final class TokenStoreTests: XCTestCase {
    func testMemoryStoreRoundTripAndClear() {
        let s = MemoryTokenStore()
        XCTAssertNil(s.token(for: "https://swara.studio"))
        s.setToken("abc", for: "https://swara.studio")
        XCTAssertEqual(s.token(for: "https://swara.studio"), "abc")
        // one token per server
        XCTAssertNil(s.token(for: "http://127.0.0.1:3000"))
        s.setToken(nil, for: "https://swara.studio")
        XCTAssertNil(s.token(for: "https://swara.studio"))
    }

    /// Skipped where the process has no usable keychain (unsigned binary in CI:
    /// errSecMissingEntitlement). Locally this exercises the real item lifecycle.
    func testKeychainRoundTrip() throws {
        let store = KeychainTokenStore(service: "studio.swara.idtap.tests")
        try XCTSkipUnless(store.isAvailable(), "keychain unavailable in this environment")
        let account = "https://example.invalid/\(UUID().uuidString)"
        defer { store.setToken(nil, for: account) }
        XCTAssertNil(store.token(for: account))
        store.setToken("token-one", for: account)
        XCTAssertEqual(store.token(for: account), "token-one")
        store.setToken("token-two", for: account)   // update, not duplicate insert
        XCTAssertEqual(store.token(for: account), "token-two")
        store.setToken(nil, for: account)
        XCTAssertNil(store.token(for: account))
    }
}
