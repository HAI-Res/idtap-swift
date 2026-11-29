import CoreGraphics
import XCTest
@testable import IDTAPCanvas

/// Region edge handles, the pinned legend plate, the draw-mode preview, and the touch-target
/// arithmetic. The touch branches are pure functions so they can be checked from a Mac test run.
final class RegionEdgeAndTouchTests: XCTestCase {

    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 400)
    private let viewport = Viewport(timeStart: 0, timeEnd: 100, logFreqMin: 7, logFreqMax: 9)

    private func makeView(region: (Double, Double)? = (20, 60)) -> TimelineView {
        let view = TimelineView(frame: bounds)
        view.displayPiece = makeFlatPiece()
        view.limits = ViewportLimits(duration: 100)
        view.viewport = viewport
        view.onRegionChange = { _ in }
        view.region = region
        return view
    }

    // MARK: - Region edges

    func testEitherEdgeIsGrabbableAndTheNearerOneWins() {
        let view = makeView()                       // 20 s -> x 200, 60 s -> x 600
        XCTAssertEqual(view.regionEdge(at: CGPoint(x: 200, y: 100)), .lower)
        XCTAssertEqual(view.regionEdge(at: CGPoint(x: 205, y: 100)), .lower)
        XCTAssertEqual(view.regionEdge(at: CGPoint(x: 598, y: 100)), .upper)
        XCTAssertEqual(view.regionEdge(at: CGPoint(x: 611, y: 100)), .upper, "12 pt either side")
        XCTAssertEqual(view.regionEdge(at: CGPoint(x: 189, y: 100)), .lower)
        XCTAssertNil(view.regionEdge(at: CGPoint(x: 614, y: 100)))
        XCTAssertNil(view.regionEdge(at: CGPoint(x: 400, y: 100)), "the middle is not an edge")
        XCTAssertNil(view.regionEdge(at: CGPoint(x: 900, y: 100)))
        // With no region, or no callback, nothing is grabbable.
        XCTAssertNil(makeView(region: nil).regionEdge(at: CGPoint(x: 200, y: 100)))
        let noCallback = makeView()
        noCallback.onRegionChange = nil
        XCTAssertNil(noCallback.regionEdge(at: CGPoint(x: 200, y: 100)))
    }

    func testDraggingAnEdgeLeavesTheRegionAloneUntilRelease() {
        let view = makeView()
        var reported: [(Double, Double)?] = []
        view.onRegionChange = { reported.append($0) }
        view.beginRegionEdgeDrag(.upper, at: CGPoint(x: 600, y: 100))
        view.updateRegionEdgeDrag(to: CGPoint(x: 700, y: 100))
        view.updateRegionEdgeDrag(to: CGPoint(x: 800, y: 100))
        XCTAssertTrue(idtapRegionsEqual(view.region, (20, 60)), "the region moved before release")
        XCTAssertTrue(reported.isEmpty, "nothing should be reported mid-drag")
        view.endRegionEdgeDrag(at: CGPoint(x: 800, y: 100))
        XCTAssertTrue(idtapRegionsEqual(view.region, (20, 80)))
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(reported.first??.1 ?? -1, 80, accuracy: 1e-9)
    }

    func testDraggingTheLowerEdge() {
        let view = makeView()
        view.beginRegionEdgeDrag(.lower, at: CGPoint(x: 200, y: 100))
        view.endRegionEdgeDrag(at: CGPoint(x: 50, y: 100))
        XCTAssertTrue(idtapRegionsEqual(view.region, (5, 60)))
    }

    func testDraggingAnEdgePastTheOtherSwapsThem() {
        let view = makeView()
        var reported: (Double, Double)?
        view.onRegionChange = { reported = $0 }
        view.beginRegionEdgeDrag(.lower, at: CGPoint(x: 200, y: 100))
        view.endRegionEdgeDrag(at: CGPoint(x: 900, y: 100))     // past the upper edge at 600
        XCTAssertEqual(reported?.0 ?? -1, 60, accuracy: 1e-9)
        XCTAssertEqual(reported?.1 ?? -1, 90, accuracy: 1e-9)
        XCTAssertTrue(idtapRegionsEqual(view.region, (60, 90)))
    }

    func testACancelledOrUnmovedEdgeDragChangesNothing() {
        let view = makeView()
        var calls = 0
        view.onRegionChange = { _ in calls += 1 }
        view.beginRegionEdgeDrag(.upper, at: CGPoint(x: 600, y: 100))
        view.endRegionEdgeDrag(at: CGPoint(x: 600, y: 100))
        XCTAssertEqual(calls, 0)
        view.beginRegionEdgeDrag(.upper, at: CGPoint(x: 600, y: 100))
        view.updateRegionEdgeDrag(to: CGPoint(x: 800, y: 100))
        view.endRegionEdgeDrag(at: CGPoint(x: 800, y: 100), cancelled: true)
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(idtapRegionsEqual(view.region, (20, 60)))
    }

    func testAxisEdgeDragReportsTheSameWay() {
        let axis = TimeAxisView(frame: CGRect(x: 0, y: 0, width: 1000, height: 26))
        axis.viewport = viewport
        var reported: (Double, Double)?
        axis.onRegionChange = { reported = $0 }
        axis.region = (20, 60)
        XCTAssertEqual(axis.regionEdge(at: CGPoint(x: 601, y: 10)), .upper)
        // The ruler's ends are caught up to 12 pt away, either side (the cycle bar is small).
        XCTAssertEqual(axis.regionEdge(at: CGPoint(x: 611, y: 10)), .upper)
        XCTAssertEqual(axis.regionEdge(at: CGPoint(x: 189, y: 10)), .lower)
        XCTAssertEqual(axis.regionEdge(at: CGPoint(x: 211, y: 10)), .lower)
        XCTAssertNil(axis.regionEdge(at: CGPoint(x: 614, y: 10)))
        axis.finishEdgeDrag(.upper, toX: 750)
        XCTAssertEqual(reported?.1 ?? -1, 75, accuracy: 1e-9)
        axis.finishEdgeDrag(.lower, toX: 100, cancelled: true)
        XCTAssertEqual(reported?.0 ?? -1, 20, accuracy: 1e-9)
    }

    // MARK: - Legend

    func testLegendDefaultsToTheOppositeCornerAndCoexistsWithTheTooltip() {
        let view = makeView()
        view.style = .dark
        view.tooltipCorner = .topTrailing
        view.tooltipText = "hover"
        view.legendText = "legend"
        let renderer = TimelineRenderer(style: view.style, flipped: true)
        let tip = view.plateRect(for: "hover", corner: .topTrailing, renderer: renderer)
        let legend = view.plateRect(for: "legend", corner: view.tooltipCorner.opposite, renderer: renderer)
        XCTAssertEqual(view.tooltipCorner.opposite, .bottomLeading)
        XCTAssertFalse(tip.intersects(legend), "the two plates must never overlap")
        XCTAssertEqual(tip.maxX, bounds.maxX - view.tooltipMargin, accuracy: 0.5)
        XCTAssertEqual(legend.minX, bounds.minX + view.tooltipMargin, accuracy: 0.5)
        XCTAssertEqual(legend.maxY, bounds.maxY - view.tooltipMargin, accuracy: 0.5)
        for corner in [TimelineView.TooltipCorner.topLeading, .topTrailing, .bottomLeading, .bottomTrailing] {
            XCTAssertEqual(corner.opposite.opposite, corner)
            XCTAssertFalse(view.plateRect(for: "x", corner: corner, renderer: renderer)
                .intersects(view.plateRect(for: "x", corner: corner.opposite, renderer: renderer)))
        }
    }

    func testLegendAndTooltipCanBeSetIndependently() {
        let view = makeView()
        view.legendText = "S = sa"
        XCTAssertNil(view.tooltipText)
        view.tooltipText = "G"
        view.tooltipText = nil
        XCTAssertEqual(view.legendText, "S = sa", "clearing the hover string must not clear the legend")
    }

    // MARK: - Draw-mode preview

    func testPendingPolylineDrawsThroughItsPoints() {
        let renderer = TimelineRenderer(flipped: false)
        let points = [SIMDPoint(t: 10, lf: 7.5), SIMDPoint(t: 30, lf: 8.0), SIMDPoint(t: 50, lf: 7.6)]
        let w = Int(bounds.width), h = Int(bounds.height)
        let ctx = makeBitmapContext(width: w, height: h)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(bounds)
        renderer.drawPendingPolyline(in: ctx, rect: bounds, viewport: viewport, points: points)
        let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
        // drawPendingPolyline flips into top-left space itself, so a renderer y is a memory row.
        func hasInk(near p: CGPoint, radius: Int = 4) -> Bool {
            let col = Int(p.x), row = Int(p.y)
            for dr in -radius...radius {
                for dc in -radius...radius {
                    let r = row + dr, c = col + dc
                    guard r >= 0, r < h, c >= 0, c < w else { continue }
                    let i = (r * w + c) * 4
                    if bytes[i] < 250 || bytes[i + 1] < 250 || bytes[i + 2] < 250 { return true }
                }
            }
            return false
        }
        for p in points {
            XCTAssertTrue(hasInk(near: viewport.point(time: p.t, logFreq: p.lf, in: bounds)),
                          "no dot at (\(p.t), \(p.lf))")
        }
        // The dashes are between the points, and nothing is drawn beyond the last one.
        XCTAssertTrue(hasInk(near: viewport.point(time: 20, logFreq: 7.75, in: bounds), radius: 6))
        XCTAssertFalse(hasInk(near: viewport.point(time: 80, logFreq: 7.6, in: bounds), radius: 6))
    }

    func testPendingPolylineWithOnePointIsJustADotAndEmptyDrawsNothing() {
        let renderer = TimelineRenderer(flipped: false)
        let w = Int(bounds.width), h = Int(bounds.height)
        func inkCount(_ points: [SIMDPoint]) -> Int {
            let ctx = makeBitmapContext(width: w, height: h)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(bounds)
            renderer.drawPendingPolyline(in: ctx, rect: bounds, viewport: viewport, points: points)
            let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
            var n = 0
            for i in stride(from: 0, to: w * h * 4, by: 4) where bytes[i] < 250 || bytes[i + 1] < 250 { n += 1 }
            return n
        }
        XCTAssertEqual(inkCount([]), 0)
        let one = inkCount([SIMDPoint(t: 30, lf: 8)])
        XCTAssertGreaterThan(one, 0)
        XCTAssertLessThan(one, 60, "a single point should be one dot, not a line")
        XCTAssertGreaterThan(inkCount([SIMDPoint(t: 10, lf: 8), SIMDPoint(t: 90, lf: 8)]), one)
    }

    // MARK: - Touch targets

    func testTouchTargetsAreAtLeastFortyFourPoints() {
        // Handles: a pointer gets the drawn radius plus slack, a finger gets half a target.
        XCTAssertEqual(idtapHandleHitRadius(handleRadius: 5, touchRadius: 22, isTouch: false), 8)
        XCTAssertEqual(idtapHandleHitRadius(handleRadius: 5, touchRadius: 22, isTouch: true), 22)
        XCTAssertEqual(idtapHandleHitRadius(handleRadius: 5, touchRadius: 10, isTouch: true), 22,
                       "a too-small touch radius is raised to half a 44 pt target")
        XCTAssertGreaterThanOrEqual(idtapHandleHitRadius(handleRadius: 5, touchRadius: 22, isTouch: true) * 2,
                                    idtapMinimumTouchTarget)
        // Trajectories and region edges follow the same rule.
        XCTAssertEqual(idtapTrajectoryHitWidth(pointerWidth: 10, touchWidth: 22, isTouch: false), 10)
        XCTAssertGreaterThanOrEqual(idtapTrajectoryHitWidth(pointerWidth: 10, touchWidth: 22, isTouch: true),
                                    idtapMinimumTouchTarget / 2)
        XCTAssertEqual(idtapRegionEdgeGrab(pointerWidth: 8, touchWidth: 22, isTouch: false), 8)
        XCTAssertGreaterThanOrEqual(idtapRegionEdgeGrab(pointerWidth: 8, touchWidth: 5, isTouch: true) * 2,
                                    idtapMinimumTouchTarget)
        // The axes have to be thick enough to hit: the time axis is dragged, the pitch axis read.
        XCTAssertGreaterThanOrEqual(idtapRecommendedTimeAxisThickness(isTouch: true), idtapMinimumTouchTarget)
        XCTAssertLessThan(idtapRecommendedTimeAxisThickness(isTouch: false), idtapMinimumTouchTarget)
        XCTAssertGreaterThan(idtapRecommendedPitchAxisThickness(isTouch: true), 44)
    }

    /// An iPad-sized layout, computed with the touch metrics: does everything still fit and
    /// stay reachable? Arithmetic only — nothing has run on a device.
    func testIPadLayoutLeavesRoomForEverything() {
        let screens: [(String, CGSize)] = [
            ("iPad 10.9 landscape", CGSize(width: 1180, height: 820)),
            ("iPad 12.9 landscape", CGSize(width: 1366, height: 1024)),
            ("iPad 10.9 portrait", CGSize(width: 820, height: 1180)),
            ("Split view, half", CGSize(width: 590, height: 820)),
        ]
        for (name, screen) in screens {
            let timeAxis = idtapRecommendedTimeAxisThickness(isTouch: true)
            let pitchAxis = idtapRecommendedPitchAxisThickness(isTouch: true)
            let plot = CGRect(x: pitchAxis, y: 0,
                              width: screen.width - pitchAxis, height: screen.height - timeAxis)
            XCTAssertGreaterThanOrEqual(timeAxis, idtapMinimumTouchTarget, "\(name): axis too thin to drag")
            XCTAssertGreaterThan(plot.width, screen.width * 0.85, "\(name): the pitch axis eats the plot")
            XCTAssertGreaterThan(plot.height, screen.height * 0.9, "\(name): the time axis eats the plot")

            let view = TimelineView(frame: plot)
            view.style = .dark
            view.onRegionChange = { _ in }
            view.viewport = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: 7, logFreqMax: 9)
            let renderer = TimelineRenderer(style: view.style, flipped: true)

            // Both plates fit inside the plot and never meet, even on the narrowest layout.
            let tip = view.plateRect(for: "Ma (komal) · track 2\n0:47.2 · 293 Hz",
                                     corner: .topTrailing, renderer: renderer)
            let legend = view.plateRect(for: "S = sa   P = pa\nregion 0:44–0:58",
                                        corner: .bottomLeading, renderer: renderer)
            // Plates are placed in the view's own bounds, which is `plot` moved to the origin.
            XCTAssertTrue(view.bounds.contains(tip), "\(name): the hover plate overflows")
            XCTAssertTrue(view.bounds.contains(legend), "\(name): the legend overflows")
            XCTAssertFalse(tip.intersects(legend), "\(name): the plates collide")
            XCTAssertLessThan(tip.width, plot.width / 2, "\(name): the hover plate is half the screen")

            // A 44 pt target is a small fraction of the visible span, so grabbing an edge cannot
            // mean "anywhere in the region".
            let grab = idtapRegionEdgeGrab(pointerWidth: 8, touchWidth: 22, isTouch: true)
            XCTAssertLessThan(grab * 2, plot.width / 6, "\(name): edge grab zones would overlap")
            let handleTarget = idtapHandleHitRadius(handleRadius: 5, touchRadius: 22, isTouch: true) * 2
            XCTAssertGreaterThanOrEqual(handleTarget, idtapMinimumTouchTarget)
            XCTAssertLessThan(handleTarget, plot.height / 8, "\(name): handle targets swallow the pitch axis")
        }
    }

    func testTheViewUsesThePointerRadiiOnThisPlatformAndTheNearestHandleWins() {
        let view = makeView()
        #if canImport(UIKit)
        XCTAssertTrue(view.usesTouchTargets)
        XCTAssertGreaterThanOrEqual(view.effectiveHandleHitRadius * 2, idtapMinimumTouchTarget)
        #else
        XCTAssertFalse(view.usesTouchTargets)
        XCTAssertEqual(view.effectiveHandleHitRadius, view.handleRadius + 3)
        XCTAssertEqual(view.effectiveTrajectoryHitWidth, view.style.hitWidth)
        #endif
        // Overlapping handles: the nearest one is returned, not the first in the array.
        view.dragHandles = [
            DragHandle(trajectoryID: "a", index: 0, time: 30, logFreq: 8),
            DragHandle(trajectoryID: "a", index: 1, time: 30.3, logFreq: 8),
        ]
        view.handleRadius = 20        // make them overlap even with a pointer
        let near = view.viewport.point(time: 30.28, logFreq: 8, in: view.bounds)
        XCTAssertEqual(view.handle(at: near)?.index, 1)
        let far = view.viewport.point(time: 30.02, logFreq: 8, in: view.bounds)
        XCTAssertEqual(view.handle(at: far)?.index, 0)
        XCTAssertNil(view.handle(at: CGPoint(x: 10, y: 10)))
    }
}
