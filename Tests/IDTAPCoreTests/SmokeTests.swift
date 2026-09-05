import XCTest
@testable import IDTAPCore
final class CoreSmokeTests: XCTestCase {
    func testLinks() { XCTAssertFalse(IDTAPCore.version.isEmpty) }
}
