#if canImport(AppKit)
import AppKit
import XCTest
@testable import IDTAPCanvas

/// Mouse wheel: one notch is one quarter-view step through time; Shift + wheel (a sideways
/// delta) is a step in pitch. Trackpad deltas still accumulate to the threshold. Off means off.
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
        XCTAssertEqual(view.viewport.timeStart, before.timeStart + 5, accuracy: 1e-9, "one notch moved \(view.viewport.timeStart - before.timeStart) s")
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
        view.scrollWheel(with: wheel(dy: -10, precise: true))     // well under the 50-point threshold
        XCTAssertEqual(view.viewport, before, "a small trackpad movement should not step")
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
        XCTAssertEqual(view.viewport.timeStart, 25, accuracy: 1e-9)
        view.reverseWheelDirection = true
        view.scrollWheel(with: notch)
        view.scrollWheel(with: notch)
        XCTAssertEqual(view.viewport.timeStart, 15, accuracy: 1e-9, "reversed, the same notch should go back")
    }
}
#endif

#if canImport(AppKit)
/// Pinch zoom follows the same Reverse setting: off, spreading the fingers zooms out; on, in.
final class PinchDirectionTests: XCTestCase {
    private func makeView(reversed: Bool) -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: 120, logFreqMin: 6, logFreqMax: 11)
        view.viewport = Viewport(timeStart: 20, timeEnd: 40, logFreqMin: 7, logFreqMax: 9)
        view.reverseWheelDirection = reversed
        return view
    }

    func testSpreadZoomsOutByDefault() {
        let view = makeView(reversed: false)
        view.pinch(0.2, around: CGPoint(x: 500, y: 200))
        XCTAssertGreaterThan(view.viewport.timeSpan, 20)
    }

    func testSpreadZoomsInWhenReversed() {
        let view = makeView(reversed: true)
        view.pinch(0.2, around: CGPoint(x: 500, y: 200))
        XCTAssertLessThan(view.viewport.timeSpan, 20)
        view.resetGestureAccumulators()
        view.pinch(-0.2, around: CGPoint(x: 500, y: 200))
        XCTAssertEqual(view.viewport.timeSpan, 20, accuracy: 1e-9, "pinching back did not return")
    }
}
#endif
