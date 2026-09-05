import CoreGraphics
import QuartzCore
import XCTest
@testable import IDTAPCanvas

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// PLAN.md non-negotiable 2, enforced. Jon has vestibular migraine: a sliding playhead or a
/// momentum scroll is a health issue, not a preference. This suite fails if any layer under the
/// timeline acquires an animation on a positional property.
final class MotionAuditTests: XCTestCase {

    private func makeView() -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 900, height: 500))
        view.displayPiece = makeSyntheticPiece(count: 200, pointsPer: 40, duration: 300)
        view.limits = ViewportLimits(duration: 300)
        view.viewport = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: log2(120), logFreqMax: log2(1200))
        return view
    }

    private func allLayers(_ root: CALayer) -> [CALayer] {
        [root] + (root.sublayers ?? []).flatMap { allLayers($0) }
    }

    private func assertNoAnimations(_ view: TimelineView, allowingOpacity: Bool = false,
                                    file: StaticString = #filePath, line: UInt = #line) {
        CATransaction.flush()
        guard let root = view.layer else { return XCTFail("no backing layer", file: file, line: line) }
        for layer in allLayers(root) {
            let keys = layer.animationKeys() ?? []
            for key in keys {
                let animation = layer.animation(forKey: key)
                let path = (animation as? CABasicAnimation)?.keyPath ?? key
                if allowingOpacity && path == "opacity" { continue }
                XCTFail("layer \(type(of: layer)) animates \(path) (key \(key))", file: file, line: line)
            }
            if !allowingOpacity {
                XCTAssertNil(layer.animation(forKey: "position"), file: file, line: line)
                XCTAssertNil(layer.animation(forKey: "bounds"), file: file, line: line)
                XCTAssertNil(layer.animation(forKey: "contents"), file: file, line: line)
                XCTAssertNil(layer.animation(forKey: "opacity"), file: file, line: line)
            }
        }
    }

    func testViewportMutationsAnimateNothing() {
        let view = makeView()
        assertNoAnimations(view)
        for _ in 0..<5 { view.stepScroll() }
        assertNoAnimations(view)
        view.stepScrollVertical()
        view.zoom(byFactor: 0.5)
        view.zoomPitch(byFactor: 1.5)
        view.centerOn(time: 120)
        assertNoAnimations(view)
    }

    func testBlockPlayheadMovesWithoutAnimating() {
        let view = makeView()
        view.playheadStyle = .block
        for t in stride(from: 0.0, through: 12.0, by: 0.1) {
            view.setPlayhead(time: t)
        }
        assertNoAnimations(view)
    }

    func testGestureAccumulationAnimatesNothing() {
        let view = makeView()
        for _ in 0..<40 { view.accumulateScroll(dx: 7, dy: 3) }
        view.accumulateMagnification(0.4, around: CGPoint(x: 400, y: 200))
        assertNoAnimations(view)
    }

    func testEveryLayerHasImplicitActionsDisabled() {
        let view = makeView()
        view.playheadStyle = .dotted
        view.setPlayhead(time: 1.0)
        CATransaction.flush()
        for layer in allLayers(view.layer!) {
            for key in ["position", "bounds", "contents", "opacity"] {
                XCTAssertTrue(layer.actions?[key] is NSNull,
                              "\(type(of: layer)) has no null action for \(key)")
            }
        }
    }

    /// The dotted playhead is the one exception the brief allows, and it is opacity only: the
    /// lines never move, they fade where they were drawn.
    func testDottedPlayheadFadesOpacityOnlyAndIsBounded() {
        let view = makeView()
        view.playheadStyle = .dotted
        view.dotInterval = 0.25
        for t in stride(from: 0.0, through: 20.0, by: 0.05) { view.setPlayhead(time: t) }
        CATransaction.flush()
        var fades = 0
        for layer in allLayers(view.layer!) {
            for key in layer.animationKeys() ?? [] {
                let path = (layer.animation(forKey: key) as? CABasicAnimation)?.keyPath
                XCTAssertEqual(path, "opacity", "a dotted playhead line animates \(path ?? key)")
                fades += 1
            }
        }
        XCTAssertGreaterThan(fades, 0)
        // Bounded: the layer tree must not grow for the length of a 30-minute recording.
        let overlaySublayers = allLayers(view.layer!).count
        XCTAssertLessThan(overlaySublayers, 20, "dot layers are not being retired")
        assertNoAnimations(view, allowingOpacity: true)
    }

    /// A region drag and a tooltip are pure CoreGraphics; neither may introduce a layer that
    /// animates, and the tooltip must not move with the pointer.
    func testRegionDragAndTooltipAnimateNothing() {
        let view = makeView()
        view.regionMode = true
        view.onRegionChange = { _ in }
        view.beginRegionDrag(at: CGPoint(x: 100, y: 100))
        for x in stride(from: 110.0, through: 500.0, by: 10) {
            view.updateRegionDrag(to: CGPoint(x: x, y: 100))
        }
        view.endRegionDrag(at: CGPoint(x: 500, y: 100))
        assertNoAnimations(view)
        for text in ["S", "Ma (komal)\ntrack 2", nil] {
            view.tooltipText = text
        }
        assertNoAnimations(view)
        view.region = (10, 20)
        view.tooltipText = "still nothing moves"
        assertNoAnimations(view)
    }

    /// Edge dragging, the pinned legend and the draw-mode preview are CoreGraphics too.
    func testEdgeDragLegendAndPreviewAnimateNothing() {
        let view = makeView()
        view.onRegionChange = { _ in }
        view.region = (10, 40)
        view.beginRegionEdgeDrag(.upper, at: CGPoint(x: 600, y: 100))
        for x in stride(from: 600.0, through: 850.0, by: 25) {
            view.updateRegionEdgeDrag(to: CGPoint(x: x, y: 100))
        }
        view.endRegionEdgeDrag(at: CGPoint(x: 850, y: 100))
        assertNoAnimations(view)
        view.legendText = "S = sa\nP = pa"
        view.tooltipText = "G"
        var points: [SIMDPoint] = []
        for i in 0..<12 {
            points.append(SIMDPoint(t: 10 + Double(i), lf: 8 + 0.05 * Double(i % 3)))
            view.pendingPoints = points
        }
        assertNoAnimations(view)
        view.pendingPoints = []
        view.legendText = nil
        assertNoAnimations(view)
    }

    /// The overview strip: the box jumps to the viewport and a drag leaves a dashed ghost, so
    /// no layer under it may animate either.
    func testOverviewStripAnimatesNothing() {
        let strip = OverviewStripView(frame: CGRect(x: 0, y: 0, width: 900, height: 72))
        strip.displayPiece = makeSyntheticPiece(count: 60, pointsPer: 20, duration: 300)
        strip.viewport = Viewport(timeStart: 0, timeEnd: 30, logFreqMin: log2(120), logFreqMax: log2(1200))
        strip.onCenterRequest = { _ in }
        func assertStripStill(file: StaticString = #filePath, line: UInt = #line) {
            CATransaction.flush()
            guard let root = strip.layer else { return }
            for layer in allLayers(root) {
                let keys = (layer.animationKeys() ?? []).joined(separator: ", ")
                XCTAssertTrue(keys.isEmpty, "\(type(of: layer)) animates \(keys)", file: file, line: line)
                for key in ["position", "bounds", "contents", "opacity"] {
                    XCTAssertNil(layer.animation(forKey: key), file: file, line: line)
                }
            }
        }
        assertStripStill()
        for t in stride(from: 0.0, through: 240.0, by: 15) {
            strip.viewport = Viewport(timeStart: t, timeEnd: t + 30,
                                      logFreqMin: log2(120), logFreqMax: log2(1200))
        }
        assertStripStill()
        strip.beginBoxDrag(at: CGPoint(x: 700, y: 36))
        for x in stride(from: 700.0, through: 200.0, by: -50) {
            strip.updateBoxDrag(to: CGPoint(x: x, y: 36))
        }
        strip.endBoxDrag(at: CGPoint(x: 200, y: 36))
        assertStripStill()
    }

    /// Moving a region by its middle is a ghost too.
    func testRegionBodyDragAnimatesNothing() {
        let view = makeView()
        view.onRegionChange = { _ in }
        view.region = (30, 90)
        view.beginRegionBodyDrag(at: CGPoint(x: 450, y: 200))
        for x in stride(from: 450.0, through: 800.0, by: 25) {
            view.updateRegionBodyDrag(to: CGPoint(x: x, y: 200))
        }
        view.endRegionBodyDrag(at: CGPoint(x: 800, y: 200))
        assertNoAnimations(view)
    }

    func testViewIsNotInsideAScrollView() {
        // Structural: the view must never be given a scroll-view ancestor by anything in this
        // package. (The integrator is told the same in the brief; this is the reminder.)
        let view = makeView()
        var ancestor = view.superview
        while let a = ancestor {
            #if canImport(AppKit)
            XCTAssertFalse(a is NSScrollView)
            #else
            XCTAssertFalse(a is UIScrollView)
            #endif
            ancestor = a.superview
        }
    }

    func testStepScrollAndZoomGoThroughTheViewportAndReportBack() {
        let view = makeView()
        var reported: [Viewport] = []
        view.onViewportChange = { reported.append($0) }
        view.stepScroll()
        XCTAssertEqual(view.viewport.timeStart, 0.85 * 60, accuracy: 1e-9)
        view.zoom(byFactor: 0.5, around: view.viewport.timeStart)
        XCTAssertEqual(view.viewport.timeSpan, 30, accuracy: 1e-9)
        XCTAssertEqual(reported.count, 2)
        XCTAssertEqual(reported.last, view.viewport)
    }

    func testScrollAccumulatorOnlyFiresOnThreshold() {
        let view = makeView()
        let start = view.viewport
        view.wheelStepThreshold = 50
        view.accumulateScroll(dx: 20, dy: 0)
        XCTAssertEqual(view.viewport, start, "a small wheel delta must not move the picture at all")
        view.accumulateScroll(dx: 20, dy: 0)
        XCTAssertEqual(view.viewport, start)
        view.accumulateScroll(dx: 20, dy: 0)   // crosses 50
        XCTAssertNotEqual(view.viewport, start)
        XCTAssertEqual(view.viewport.timeStart, start.timeStart + view.wheelStepFraction * 60, accuracy: 1e-9)
    }

    func testHitTestingThroughTheView() {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 500))
        view.displayPiece = makeFlatPiece()
        view.limits = ViewportLimits(duration: 20)
        view.viewport = Viewport(timeStart: 0, timeEnd: 20, logFreqMin: log2(120), logFreqMax: log2(1200))
        let traj = view.cache!.entries[2].trajectory
        let mid = traj.points[traj.points.count / 2]
        let p = view.viewport.point(time: mid.t, logFreq: mid.lf, in: view.bounds)
        XCTAssertEqual(view.trajectory(at: p)?.id, traj.id)
        XCTAssertNil(view.trajectory(at: CGPoint(x: p.x, y: p.y + 25)))
        let coords = view.coordinates(at: p)
        XCTAssertEqual(coords.time, mid.t, accuracy: 1e-6)
        XCTAssertEqual(coords.logFreq, mid.lf, accuracy: 1e-6)
    }
}
