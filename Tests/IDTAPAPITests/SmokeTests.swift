import XCTest
@testable import IDTAPAPI
final class APISmokeTests: XCTestCase {
    func testBaseURL() { XCTAssertEqual(IDTAPClient().baseURL.host, "swara.studio") }
}
