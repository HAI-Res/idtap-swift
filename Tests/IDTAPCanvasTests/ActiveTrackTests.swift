import XCTest
@testable import IDTAPCanvas

/// #17 step 5: with a track being edited, the other tracks are drawn faded and can't be hit.
final class ActiveTrackTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: 400, height: 200)
    private let viewport = Viewport(timeStart: 0, timeEnd: 10, logFreqMin: 7, logFreqMax: 9)

    /// Two flat lines at the same pitch, one per track, side by side in time.
    private func cache() -> DisplayCache {
        func line(_ id: String, track: Int, from t0: Double) -> DisplayTrajectory {
            DisplayTrajectory(id: id, track: track, string: 0,
                              points: (0...20).map { SIMDPoint(t: t0 + Double($0) * 0.2, lf: 8) },
                              trajectoryID: 1, isSilent: false)
        }
        return DisplayCache(piece: DisplayPiece(duration: 10, trajectories: [
            line("a", track: 0, from: 1), line("b", track: 1, from: 6),
        ], markers: [
            DisplayMarker(kind: .pluck, time: 1, logFreq: 8, layer: 0, trajectoryID: "a"),
            DisplayMarker(kind: .pluck, time: 6, logFreq: 8, layer: 1, trajectoryID: "b"),
        ]))
    }

    private func point(_ t: Double) -> CGPoint { viewport.point(time: t, logFreq: 8, in: rect) }

    func testOnlyTheActiveTrackIsHittable() {
        let c = cache()
        var tester = TimelineHitTester()
        XCTAssertEqual(tester.trajectory(at: point(2), in: rect, viewport: viewport, cache: c)?.id, "a")
        XCTAssertEqual(tester.trajectory(at: point(7), in: rect, viewport: viewport, cache: c)?.id, "b")
        tester.activeTrack = 1
        XCTAssertNil(tester.trajectory(at: point(2), in: rect, viewport: viewport, cache: c))
        XCTAssertEqual(tester.trajectory(at: point(7), in: rect, viewport: viewport, cache: c)?.id, "b")
        XCTAssertNil(tester.marker(at: point(1), in: rect, viewport: viewport, cache: c))
        XCTAssertEqual(tester.marker(at: point(6), in: rect, viewport: viewport, cache: c)?.layer, 1)
    }

    /// The faded track's line comes out at about `inactiveTrackAlpha` of the active one's.
    func testInactiveTrackIsDrawnFaded() {
        func alpha(at t: Double, active: Int?) -> UInt8 {
            var options = DisplayOptions()
            options.activeTrack = active
            let renderer = TimelineRenderer(options: options, flipped: true)
            let ctx = makeBitmapContext(width: Int(rect.width), height: Int(rect.height))
            renderer.drawTrajectories(in: ctx, rect: rect, viewport: viewport, cache: cache(), selection: [])
            let p = point(t)
            let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
            // Bitmap rows run bottom-up; the stroke is a few points thick, so either way the
            // pixel at the line's centre is covered.
            let row = Int(rect.height) - 1 - Int(p.y)
            return data[(row * Int(rect.width) + Int(p.x)) * 4 + 3]
        }
        XCTAssertGreaterThan(alpha(at: 2, active: nil), 200)
        XCTAssertGreaterThan(alpha(at: 7, active: nil), 200)
        XCTAssertGreaterThan(alpha(at: 7, active: 1), 200, "the edited track stays at full strength")
        let faded = alpha(at: 2, active: 1)
        XCTAssertGreaterThan(faded, 30)
        XCTAssertLessThan(faded, 120, "the other track is drawn at roughly 30% opacity")
    }
}
