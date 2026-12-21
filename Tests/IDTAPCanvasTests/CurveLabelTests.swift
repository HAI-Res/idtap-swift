import XCTest
@testable import IDTAPCanvas

final class CurveLabelTests: XCTestCase {
    func testSelectionAndSeparateRows() {
        typealias Label = TimelineRenderer.CurveLabel
        let labels = [
            Label(point: .zero, text: "first", selected: false, faded: false),
            Label(point: CGPoint(x: 10, y: 0), text: "selected", selected: true, faded: false),
            Label(point: CGPoint(x: 12, y: 38), text: "background", selected: false, faded: true),
            Label(point: CGPoint(x: 12, y: 38), text: "second", selected: false, faded: false)
        ]
        XCTAssertEqual(Label.visible(labels, size: 15) { _ in 45 }.map(\.caption), ["selected", "second"])
    }

    func testOnlyTheCaptionIsShortened() {
        let original = String(repeating: "nei5 hou2 ", count: 20)
        let label = TimelineRenderer.CurveLabel(point: .zero, text: original, selected: false, faded: false)
        XCTAssertEqual(label.caption, "nei5…")
        XCTAssertEqual(label.text, original)
    }
}
