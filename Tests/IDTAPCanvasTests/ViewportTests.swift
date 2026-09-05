import CoreGraphics
import XCTest
@testable import IDTAPCanvas

final class ViewportTests: XCTestCase {
    let rect = CGRect(x: 0, y: 0, width: 800, height: 400)
    let limits = ViewportLimits(duration: 600)

    private func makeViewport() -> Viewport {
        Viewport(timeStart: 10, timeEnd: 40, logFreqMin: 7, logFreqMax: 9)
    }

    func testTimeToXRoundTrip() {
        let v = makeViewport()
        for t in stride(from: 10.0, through: 40.0, by: 0.75) {
            let x = v.x(forTime: t, in: rect)
            XCTAssertEqual(v.time(forX: x, in: rect), t, accuracy: 1e-9)
        }
        XCTAssertEqual(v.x(forTime: 10, in: rect), 0, accuracy: 1e-9)
        XCTAssertEqual(v.x(forTime: 40, in: rect), 800, accuracy: 1e-9)
        XCTAssertEqual(v.x(forTime: 25, in: rect), 400, accuracy: 1e-9)
    }

    func testLogFreqToYRoundTripIsTopDown() {
        let v = makeViewport()
        for lf in stride(from: 7.0, through: 9.0, by: 0.05) {
            let y = v.y(forLogFreq: lf, in: rect)
            XCTAssertEqual(v.logFreq(forY: y, in: rect), lf, accuracy: 1e-9)
        }
        // logFreqMax is at the TOP (y == 0), as in yScale.domain([logMax, logMin]).
        XCTAssertEqual(v.y(forLogFreq: 9, in: rect), 0, accuracy: 1e-9)
        XCTAssertEqual(v.y(forLogFreq: 7, in: rect), 400, accuracy: 1e-9)
    }

    func testAffineTransformMatchesScalarMapping() {
        let v = makeViewport()
        let m = v.affineTransform(in: CGRect(x: 12, y: 5, width: 800, height: 400))
        let r = CGRect(x: 12, y: 5, width: 800, height: 400)
        for (t, lf) in [(10.0, 7.0), (25.0, 8.25), (40.0, 9.0), (33.3, 7.9)] {
            let p = CGPoint(x: t, y: lf).applying(m)
            XCTAssertEqual(p.x, v.x(forTime: t, in: r), accuracy: 1e-6)
            XCTAssertEqual(p.y, v.y(forLogFreq: lf, in: r), accuracy: 1e-6)
        }
    }

    func testStepScrollMovesByFractionOfSpan() {
        let v = makeViewport()
        let moved = v.scrolled(byFraction: 0.85, limits: limits)
        XCTAssertEqual(moved.timeStart, 10 + 0.85 * 30, accuracy: 1e-9)
        XCTAssertEqual(moved.timeSpan, v.timeSpan, accuracy: 1e-9)
    }

    func testStepScrollClampsToZero() {
        let v = makeViewport()
        var moved = v
        for _ in 0..<10 { moved = moved.scrolled(byFraction: -0.85, limits: limits) }
        XCTAssertEqual(moved.timeStart, 0, accuracy: 1e-12)
        XCTAssertEqual(moved.timeEnd, 30, accuracy: 1e-12)
    }

    func testStepScrollClampsToDuration() {
        var v = makeViewport()
        for _ in 0..<100 { v = v.scrolled(byFraction: 0.85, limits: limits) }
        XCTAssertEqual(v.timeEnd, limits.duration, accuracy: 1e-9)
        XCTAssertEqual(v.timeSpan, 30, accuracy: 1e-9)
    }

    func testStepScrollPinsWhenWholePieceVisible() {
        let v = Viewport(timeStart: 0, timeEnd: 900, logFreqMin: 7, logFreqMax: 9)
        let moved = v.scrolled(byFraction: 0.85, limits: limits)
        XCTAssertEqual(moved.timeStart, 0, accuracy: 1e-12)
        XCTAssertEqual(moved.timeEnd, 900, accuracy: 1e-12)
    }

    func testVerticalScrollClampsToPitchLimits() {
        var v = makeViewport()
        for _ in 0..<50 { v = v.scrolledVertically(byFraction: 0.5, limits: limits) }
        XCTAssertEqual(v.logFreqMax, limits.logFreqMax, accuracy: 1e-9)
        XCTAssertEqual(v.logFreqSpan, 2, accuracy: 1e-9)
        for _ in 0..<100 { v = v.scrolledVertically(byFraction: -0.5, limits: limits) }
        XCTAssertEqual(v.logFreqMin, limits.logFreqMin, accuracy: 1e-9)
    }

    func testZoomKeepsAnchorFixed() {
        // Mid-piece so no clamp interferes: the anchor invariant holds only while the zoomed
        // viewport still fits inside [0, duration] (clamping deliberately wins over it).
        let v = Viewport(timeStart: 300, timeEnd: 330, logFreqMin: 7, logFreqMax: 9)
        let r = rect
        for anchor in [300.0, 307.5, 315.0, 329.0] {
            for factor in [0.5, 0.8, 1.25, 2.0] {
                let z = v.zoomedTime(byFactor: factor, around: anchor, limits: limits)
                XCTAssertEqual(z.x(forTime: anchor, in: r), v.x(forTime: anchor, in: r), accuracy: 1e-6,
                               "anchor \(anchor) factor \(factor)")
                XCTAssertEqual(z.timeSpan, v.timeSpan * factor, accuracy: 1e-9)
            }
        }
    }

    func testPitchZoomKeepsAnchorFixed() {
        let v = makeViewport()
        let z = v.zoomedLogFreq(byFactor: 0.5, around: 8.0, limits: limits)
        XCTAssertEqual(z.y(forLogFreq: 8.0, in: rect), v.y(forLogFreq: 8.0, in: rect), accuracy: 1e-6)
        XCTAssertEqual(z.logFreqSpan, 1.0, accuracy: 1e-9)
    }

    func testZoomClampsSpanAndStaysInsideLimits() {
        let v = makeViewport()
        let tiny = v.zoomedTime(byFactor: 0.0001, around: 25, limits: limits)
        XCTAssertEqual(tiny.timeSpan, limits.minTimeSpan, accuracy: 1e-9)
        let huge = v.zoomedTime(byFactor: 1000, around: 25, limits: limits)
        XCTAssertEqual(huge.timeSpan, limits.duration, accuracy: 1e-9)
        XCTAssertEqual(huge.timeStart, 0, accuracy: 1e-9)
        // zooming out near the end must not walk off the right edge
        let atEnd = Viewport(timeStart: 570, timeEnd: 600, logFreqMin: 7, logFreqMax: 9)
        let out = atEnd.zoomedTime(byFactor: 2, around: 600, limits: limits)
        XCTAssertEqual(out.timeEnd, 600, accuracy: 1e-9)
        XCTAssertEqual(out.timeStart, 540, accuracy: 1e-9)
    }

    func testCenterOnClamps() {
        let v = makeViewport()
        XCTAssertEqual(v.centered(onTime: 300, limits: limits).timeStart, 285, accuracy: 1e-9)
        XCTAssertEqual(v.centered(onTime: 0, limits: limits).timeStart, 0, accuracy: 1e-12)
        XCTAssertEqual(v.centered(onTime: 600, limits: limits).timeEnd, 600, accuracy: 1e-9)
    }

    func testSecondsPerPoint() {
        let v = makeViewport()
        XCTAssertEqual(v.secondsPerPoint(in: rect), 30.0 / 800.0, accuracy: 1e-12)
        XCTAssertEqual(v.logFreqPerPoint(in: rect), 2.0 / 400.0, accuracy: 1e-12)
    }
}
