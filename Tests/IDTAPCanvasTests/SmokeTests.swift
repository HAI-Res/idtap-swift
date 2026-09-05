import XCTest
@testable import IDTAPCanvas
final class CanvasSmokeTests: XCTestCase {
    func testViewport() {
        let v = Viewport(timeStart: 0, timeEnd: 30, logFreqMin: 6, logFreqMax: 11)
        XCTAssertEqual(v.timeSpan, 30)
    }
}
