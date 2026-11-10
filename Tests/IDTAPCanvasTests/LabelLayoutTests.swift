import XCTest
@testable import IDTAPCanvas

/// Labels of nearby notes are spread so they do not print on top of each other; none is
/// dropped; a label with room keeps its usual place; and scrolling never re-arranges them
/// (the layout depends on the zoom only).
final class LabelLayoutTests: XCTestCase {

    private func key(pps: Double = 50, ppo: Double = 200) -> DisplayCache.LabelLayoutKey {
        DisplayCache.LabelLayoutKey(pointsPerSecond: pps, pointsPerOctave: ppo, sargam: true, phonemes: true,
                                    sargamSize: 14, phonemeSize: 15)
    }
    private let measure: (String, CGFloat) -> CGFloat = { text, size in CGFloat(text.count) * size * 0.6 }

    private func rect(_ m: DisplayMarker, _ o: CGPoint, _ k: DisplayCache.LabelLayoutKey) -> CGRect {
        let size: CGFloat = m.kind == .sargamLabel ? 14 : 15
        let w = measure(m.text!, size) + 2, h = size * 0.85
        let c = CGPoint(x: m.time * k.pointsPerSecond + o.x, y: -m.logFreq! * k.pointsPerOctave + o.y)
        return CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
    }

    func testCrowdedLabelsAreSpreadAndNoneIsDropped() {
        // "R R" and "S S": two notes 0.05 s apart at the same pitch, plus a vowel on each.
        let lf = 8.0
        let markers = [
            DisplayMarker(kind: .sargamLabel, time: 10.00, logFreq: lf, text: "R", position: 0),
            DisplayMarker(kind: .vowel, time: 10.00, logFreq: lf, text: "a"),
            DisplayMarker(kind: .sargamLabel, time: 10.05, logFreq: lf, text: "R", position: 0),
            DisplayMarker(kind: .vowel, time: 10.05, logFreq: lf, text: "a"),
        ]
        let cache = DisplayCache(piece: DisplayPiece(duration: 20, trajectories: [], sargamLines: [], markers: markers))
        let k = key()
        let offsets = cache.labelOffsets(for: k, measure: measure)
        XCTAssertEqual(offsets.count, cache.markers.count, "a label was dropped")
        let rects = cache.markers.indices.map { rect(cache.markers[$0], offsets[$0]!, k) }
        for a in rects.indices { for b in rects.indices where b > a {
            XCTAssertFalse(rects[a].intersects(rects[b]), "labels \(a) and \(b) overlap: \(rects[a]) \(rects[b])")
        } }
    }

    func testALabelWithRoomKeepsItsUsualPlace() {
        let markers = [DisplayMarker(kind: .sargamLabel, time: 5, logFreq: 8, text: "G", position: 1)]
        let cache = DisplayCache(piece: DisplayPiece(duration: 20, trajectories: [], sargamLines: [], markers: markers))
        XCTAssertEqual(cache.labelOffsets(for: key(), measure: measure)[0], CGPoint(x: 0, y: -15))
    }

    func testScrollingKeepsTheArrangementAndZoomRecomputes() {
        var markers: [DisplayMarker] = []
        for i in 0..<200 {
            markers.append(DisplayMarker(kind: .sargamLabel, time: Double(i) * 0.07, logFreq: 8 + 0.01 * Double(i % 3), text: "S", position: 0))
        }
        let cache = DisplayCache(piece: DisplayPiece(duration: 20, trajectories: [], sargamLines: [], markers: markers))
        let first = cache.labelOffsets(for: key(), measure: measure)
        // Scrolling changes the viewport's start, not the key: the same arrangement comes back.
        XCTAssertEqual(cache.labelOffsets(for: key(), measure: measure), first)
        // Zooming in spreads notes out, so fewer labels need to move.
        let zoomed = cache.labelOffsets(for: key(pps: 400), measure: measure)
        let movedFirst = first.values.filter { $0 != CGPoint(x: 0, y: 15) }.count
        let movedZoomed = zoomed.values.filter { $0 != CGPoint(x: 0, y: 15) }.count
        XCTAssertLessThan(movedZoomed, movedFirst)
    }
}
