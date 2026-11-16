#if canImport(AppKit)
import AppKit
import XCTest
@testable import IDTAPCanvas

/// Mouse wheel: one notch is one quarter-view step through time; Shift + wheel (a sideways
/// delta) is a step in pitch. Trackpad deltas still accumulate to a (small) threshold. Off means off.
final class WheelScrollTests: XCTestCase {

    private func makeView() -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: 120, logFreqMin: 6, logFreqMax: 11)
        view.viewport = Viewport(timeStart: 20, timeEnd: 40, logFreqMin: 7, logFreqMax: 9)
        view.wheelScrollingEnabled = true
        return view
    }

    /// A scroll event as a mouse (lines) or a trackpad (pixels) produces it.
    private func wheel(dy: Int32, dx: Int32 = 0, precise: Bool) -> NSEvent {
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                         wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        if precise { cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
        return NSEvent(cgEvent: cg)!
    }

    func testOneMouseNotchIsOneQuarterViewThroughTime() {
        let view = makeView()
        let before = view.viewport
        let e = wheel(dy: -1, precise: false)
        XCTAssertFalse(e.hasPreciseScrollingDeltas)
        view.scrollWheel(with: e)
        XCTAssertEqual(view.viewport.timeStart, before.timeStart - 5, accuracy: 1e-9, "one notch moved \(view.viewport.timeStart - before.timeStart) s")
        XCTAssertEqual(view.viewport.logFreqMin, before.logFreqMin, accuracy: 1e-9, "a plain wheel notch moved the pitch")
        view.scrollWheel(with: wheel(dy: 1, precise: false))
        XCTAssertEqual(view.viewport.timeStart, before.timeStart, accuracy: 1e-9, "the opposite notch did not come back")
    }

    func testShiftWheelSidewaysDeltaMovesPitch() {
        let view = makeView()
        let before = view.viewport
        view.scrollWheel(with: wheel(dy: 0, dx: 1, precise: false))
        XCTAssertEqual(view.viewport.timeStart, before.timeStart, accuracy: 1e-9)
        XCTAssertEqual(abs(view.viewport.logFreqMin - before.logFreqMin), 0.5, accuracy: 1e-9, "Shift + wheel should move a quarter of the 2-octave view")
    }

    func testTrackpadStillAccumulatesToTheThreshold() {
        let view = makeView()
        let before = view.viewport
        view.scrollWheel(with: wheel(dy: -3, precise: true))      // under the 5-point threshold
        XCTAssertEqual(view.viewport, before, "a small trackpad movement should not step")
    }

    /// Trackpad steps are small (issue #12): 10 pt of travel is two steps of 1/40 of the view,
    /// set once, not a quarter-screen jump.
    func testTrackpadStepsAreSmall() {
        let view = makeView()
        var reported: [Viewport] = []
        view.onViewportChange = { reported.append($0) }
        let before = view.viewport
        view.scrollWheel(with: wheel(dy: -10, precise: true))
        XCTAssertEqual(abs(view.viewport.logFreqMin - before.logFreqMin), 2.0 / 40 * 2, accuracy: 1e-9)
        XCTAssertEqual(reported.count, 1, "one event, one viewport change")
    }

    func testWheelOffMeansOff() {
        let view = makeView()
        view.wheelScrollingEnabled = false
        let before = view.viewport
        view.scrollWheel(with: wheel(dy: -3, precise: false))
        XCTAssertEqual(view.viewport, before)
    }
}
#endif

#if canImport(AppKit)
/// Reverse flips both directions, for a mouse wheel and a trackpad alike.
final class ReversedWheelScrollTests: XCTestCase {
    func testReversedNotchGoesTheOtherWay() {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: 120, logFreqMin: 6, logFreqMax: 11)
        view.viewport = Viewport(timeStart: 20, timeEnd: 40, logFreqMin: 7, logFreqMax: 9)
        view.wheelScrollingEnabled = true
        let notch = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -1, wheel2: 0, wheel3: 0)!)!
        view.scrollWheel(with: notch)
        XCTAssertEqual(view.viewport.timeStart, 15, accuracy: 1e-9)
        view.reverseWheelDirection = true
        view.scrollWheel(with: notch)
        view.scrollWheel(with: notch)
        XCTAssertEqual(view.viewport.timeStart, 25, accuracy: 1e-9, "reversed, the same notch should go back")
    }
}
#endif

#if canImport(AppKit)
/// A trackpad moves the picture with the fingers on both axes, and a pinch zooms with them;
/// Reverse flips all three together.
final class TrackpadDirectionTests: XCTestCase {
    private func makeView(reversed: Bool) -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: 120, logFreqMin: 6, logFreqMax: 11)
        view.viewport = Viewport(timeStart: 20, timeEnd: 40, logFreqMin: 7, logFreqMax: 9)
        view.wheelScrollingEnabled = true
        view.reverseWheelDirection = reversed
        return view
    }

    /// AppKit's deltas for a finger movement: with natural scrolling on (the Mac default) they
    /// move the content with the fingers (right: +x; up: −y); off, the other way.
    private func deltas(right: CGFloat = 0, up: CGFloat = 0, natural: Bool) -> (CGFloat, CGFloat) {
        natural ? (right, -up) : (-right, up)
    }

    func testSwipeRightGoesBackInTimeAndSwipeUpGoesDownInPitch() {
        for natural in [true, false] {
            let (rx, ry) = deltas(right: 60, natural: natural)
            let r = TimelineView.trackpadCameraMove(deltaX: rx, deltaY: ry, invertedFromDevice: natural, reversed: false)
            XCTAssertLessThan(r.dx, 0, "swipe right should go back in time (natural \(natural))")
            XCTAssertEqual(r.dy, 0)
            let (ux, uy) = deltas(up: 60, natural: natural)
            let u = TimelineView.trackpadCameraMove(deltaX: ux, deltaY: uy, invertedFromDevice: natural, reversed: false)
            XCTAssertLessThan(u.dy, 0, "swipe up should go down in pitch (natural \(natural))")
        }
    }

    func testReverseFlipsSwipes() {
        let r = TimelineView.trackpadCameraMove(deltaX: 60, deltaY: 0, invertedFromDevice: true, reversed: true)
        XCTAssertGreaterThan(r.dx, 0)
        let u = TimelineView.trackpadCameraMove(deltaX: 0, deltaY: -60, invertedFromDevice: true, reversed: true)
        XCTAssertGreaterThan(u.dy, 0)
    }

    /// The view applies them: a synthetic swipe (device flag off) of fingers moving right.
    func testTheViewMovesAsComputed() {
        let view = makeView(reversed: false)
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -60, wheel3: 0)!
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let e = NSEvent(cgEvent: cg)!
        XCTAssertFalse(e.isDirectionInvertedFromDevice)
        view.scrollWheel(with: e)
        XCTAssertLessThan(view.viewport.timeStart, 20, "fingers right (natural scrolling off) should go back in time")
    }

    func testPinchTogetherZoomsOutAndReverseFlipsIt() {
        let view = makeView(reversed: false)
        view.pinch(-0.2, around: CGPoint(x: 500, y: 200))
        XCTAssertGreaterThan(view.viewport.timeSpan, 20)
        view.resetGestureAccumulators()
        view.pinch(0.2, around: CGPoint(x: 500, y: 200))
        XCTAssertEqual(view.viewport.timeSpan, 20, accuracy: 1e-9, "spreading back did not return")
        let rev = makeView(reversed: true)
        rev.pinch(-0.2, around: CGPoint(x: 500, y: 200))
        XCTAssertLessThan(rev.viewport.timeSpan, 20)
    }
}
#endif

/// The view takes a new piece whenever anything drawn changes, including one moved point
/// (a dot drag changes no counts or ids).
final class DisplayFingerprintTests: XCTestCase {
    func testOneMovedPointChangesTheFingerprint() {
        let line = DisplayTrajectory(id: "a", track: 0, string: 0, points: [SIMDPoint(t: 0, lf: 8), SIMDPoint(t: 1, lf: 8.2)],
                                     trajectoryID: 1, isSilent: false)
        let a = DisplayPiece(duration: 2, trajectories: [line])
        var moved = line
        moved.points[1].lf = 8.25
        let b = DisplayPiece(duration: 2, trajectories: [moved])
        XCTAssertNotEqual(idtapFingerprint(a), idtapFingerprint(b))
        XCTAssertEqual(idtapFingerprint(a), idtapFingerprint(DisplayPiece(duration: 2, trajectories: [line])))
        var c = a
        c.trajectories[0].points[0].t = 0.1
        XCTAssertNotEqual(idtapFingerprint(c), idtapFingerprint(a), "mutation in place updates the hash")
    }
}
