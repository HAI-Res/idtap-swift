import XCTest
@testable import IDTAPCanvas

/// A syllable is clicked as its own thing: its diamond on the curve, or its box in the line
/// along the bottom of the plot.
final class SyllableHitTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: 400, height: 200)
    private let viewport = Viewport(timeStart: 0, timeEnd: 10, logFreqMin: 7, logFreqMax: 9)

    /// Syllables starting at 1 s and 4 s on track 0, and one at 6 s on track 1.
    private func cache() -> DisplayCache {
        DisplayCache(piece: DisplayPiece(duration: 10, trajectories: [], markers: [
            DisplayMarker(kind: .syllable, time: 1, logFreq: 8, layer: 0, trajectoryID: "a"),
            DisplayMarker(kind: .pluck, time: 1, logFreq: 8, layer: 0, trajectoryID: "a"),
            DisplayMarker(kind: .syllable, time: 4, logFreq: 8, layer: 0, trajectoryID: "b"),
            DisplayMarker(kind: .syllable, time: 6, logFreq: 8, layer: 1, trajectoryID: "c"),
        ]))
    }

    private func hit(_ tester: TimelineHitTester, _ p: CGPoint, lane: CGFloat = 24) -> String? {
        tester.syllable(at: p, in: rect, viewport: viewport, cache: cache(), laneHeight: lane)?.trajectoryID
    }

    func testTheDiamondOnTheCurve() {
        let t = TimelineHitTester()
        let at = viewport.point(time: 4, logFreq: 8, in: rect)
        XCTAssertEqual(hit(t, at), "b")
        XCTAssertEqual(hit(t, CGPoint(x: at.x + 5, y: at.y - 3)), "b", "within the marker radius")
        XCTAssertNil(hit(t, CGPoint(x: at.x + 30, y: at.y)), "the curve away from the diamond is the trajectory's")
        XCTAssertEqual(hit(t, viewport.point(time: 1, logFreq: 8, in: rect)), "a", "not the pluck at the same place")
    }

    func testTheBoxInTheLineAlongTheBottom() {
        let t = TimelineHitTester()
        func lane(_ time: Double) -> CGPoint { CGPoint(x: viewport.x(forTime: time, in: rect), y: rect.maxY - 5) }
        XCTAssertEqual(hit(t, lane(2.5)), "a", "from its start to the next syllable's start")
        XCTAssertEqual(hit(t, lane(4.2)), "b")
        XCTAssertNil(hit(t, lane(0.5)), "before the first syllable")
        XCTAssertNil(hit(t, lane(2.5), lane: 0), "no line shown: nothing to click there")
    }

    func testOnlyTheEditedTrackWhenThereIsOne() {
        var t = TimelineHitTester()
        let at = viewport.point(time: 6, logFreq: 8, in: rect)
        XCTAssertEqual(hit(t, at), "c")
        t.activeTrack = 0
        XCTAssertNil(hit(t, at))
        t.activeTrack = nil
        t.hiddenTracks = [1]
        XCTAssertNil(hit(t, at))
    }
}
