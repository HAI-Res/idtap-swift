import CoreGraphics
import QuartzCore
import XCTest
@testable import IDTAPCanvas

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The loop region, the hover tooltip, selection-coloured glyphs, and the axis's real-time
/// labels. Geometry and callbacks; the motion audit covers the "nothing animates" half.
final class RegionAndTooltipTests: XCTestCase {

    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 400)
    private let viewport = Viewport(timeStart: 0, timeEnd: 100, logFreqMin: 7, logFreqMax: 9)

    private func makeView() -> TimelineView {
        let view = TimelineView(frame: bounds)
        view.displayPiece = makeFlatPiece()
        view.limits = ViewportLimits(duration: 100)
        view.viewport = viewport
        return view
    }

    /// Columns (view x) where the given row has non-background ink.
    private func inkColumns(row: Int, draw: (CGContext, CGRect) -> Void) -> Set<Int> {
        let w = Int(bounds.width), h = Int(bounds.height)
        let ctx = makeBitmapContext(width: w, height: h)
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(bounds)
        draw(ctx, bounds)
        guard let data = ctx.data else { return [] }
        let bytes = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        let memoryRow = h - row - 1        // the renderer's y counted from the top
        var out: Set<Int> = []
        for col in 0..<w {
            let i = (memoryRow * w + col) * 4
            if bytes[i] < 250 || bytes[i + 1] < 250 || bytes[i + 2] < 250 { out.insert(col) }
        }
        return out
    }

    // MARK: - Region

    func testRegionWashCoversExactlyTheSelectedTimes() {
        let renderer = TimelineRenderer(flipped: false)
        let columns = inkColumns(row: 200) { ctx, rect in
            renderer.drawRegion(in: ctx, rect: rect, viewport: self.viewport, region: 20...35)
        }
        XCTAssertFalse(columns.isEmpty)
        // 20 s and 35 s of a 100 s window across 1000 pt: x 200…350.
        XCTAssertEqual(columns.min()!, 199, accuracy: 2)
        XCTAssertEqual(columns.max()!, 350, accuracy: 2)
        XCTAssertFalse(columns.contains(100))
        XCTAssertFalse(columns.contains(500))
        XCTAssertTrue(columns.contains(300))
    }

    func testRegionOutsideTheViewportDrawsNothing() {
        let renderer = TimelineRenderer(flipped: false)
        XCTAssertTrue(inkColumns(row: 200) { ctx, rect in
            renderer.drawRegion(in: ctx, rect: rect, viewport: self.viewport, region: 200...300)
        }.isEmpty)
    }

    func testRegionDragOnTheViewReportsAndDrawsIt() {
        let view = makeView()
        var reported: [(Double, Double)?] = []
        view.regionMode = true
        view.onRegionChange = { reported.append($0) }
        view.simulateRegionDrag(fromX: 100, toX: 400)
        XCTAssertEqual(reported.count, 1)
        let r = try? XCTUnwrap(reported.first ?? nil)
        XCTAssertEqual(r?.0 ?? -1, 10, accuracy: 1e-9)
        XCTAssertEqual(r?.1 ?? -1, 40, accuracy: 1e-9)
        XCTAssertTrue(idtapRegionsEqual(view.region, (10, 40)))
    }

    func testABackwardsDragIsNormalised() {
        let view = makeView()
        view.regionMode = true
        var reported: (Double, Double)?
        view.onRegionChange = { reported = $0 }
        view.simulateRegionDrag(fromX: 700, toX: 300)
        XCTAssertEqual(reported?.0 ?? -1, 30, accuracy: 1e-9)
        XCTAssertEqual(reported?.1 ?? -1, 70, accuracy: 1e-9)
    }

    func testAPressWithoutMovementClearsTheRegion() {
        let view = makeView()
        view.regionMode = true
        view.region = (10, 40)
        var calls = 0
        var reported: (Double, Double)? = (1, 2)
        view.onRegionChange = { calls += 1; reported = $0 }
        view.simulateRegionDrag(fromX: 500, toX: 501)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(reported)
        XCTAssertNil(view.region)
    }

    func testRegionModeOffLeavesClicksAlone() {
        let view = makeView()
        var background = 0
        view.onBackgroundClick = { _, _ in background += 1 }
        view.onRegionChange = { _ in XCTFail("no region drag should start") }
        view.regionMode = false
        view.performClick(at: CGPoint(x: 500, y: 20))
        XCTAssertEqual(background, 1)
    }

    func testAxisDragSelectsARegionAndAClickScrubs() {
        let axis = TimeAxisView(frame: CGRect(x: 0, y: 0, width: 1000, height: 26))
        axis.viewport = viewport
        var region: (Double, Double)?
        var scrubs: [Double] = []
        axis.onRegionChange = { region = $0 }
        axis.onScrub = { scrubs.append($0) }
        axis.finishRegionDrag(fromX: 250, toX: 750)
        XCTAssertEqual(region?.0 ?? -1, 25, accuracy: 1e-9)
        XCTAssertEqual(region?.1 ?? -1, 75, accuracy: 1e-9)
        XCTAssertTrue(scrubs.isEmpty)
        axis.finishRegionDrag(fromX: 400, toX: 401)
        XCTAssertEqual(scrubs, [40])
        XCTAssertNil(region)
    }

    // MARK: - Real time on the axis

    func testTimeOffsetShiftsTheLabelsButNotTheTicks() {
        let v = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: 7, logFreqMax: 9)
        let plain = idtapTimeAxisTicks(viewport: v)
        XCTAssertEqual(plain.first?.label, "0:00")
        XCTAssertEqual(plain.map(\.label), ["0:00", "0:10", "0:20", "0:30", "0:40", "0:50", "1:00"])
        let shifted = idtapTimeAxisTicks(viewport: v, timeOffset: 512)
        XCTAssertEqual(shifted.map(\.time), plain.map(\.time), "the ticks stay in musical time")
        XCTAssertEqual(shifted.first?.label, "8:32")
        XCTAssertEqual(shifted.last?.label, "9:32")
        // Past an hour the labels grow an hours field.
        XCTAssertEqual(idtapTimeAxisTicks(viewport: v, timeOffset: 3600).first?.label, "1:00:00")
    }

    func testZoomedInLabelsShowFractionsSoNoTwoRepeat() {
        // The ruler printed 0:00 0:00 0:01 0:01 once ticks were half a second apart.
        for (span, first) in [(3.0, ["0:00.0", "0:00.5", "0:01.0"]), (1.5, ["0:00.00", "0:00.25", "0:00.50"]), (0.6, ["0:00.0", "0:00.1"])] {
            let labels = idtapTimeAxisTicks(viewport: Viewport(timeStart: 0, timeEnd: span, logFreqMin: 7, logFreqMax: 9)).map(\.label)
            XCTAssertEqual(Array(labels.prefix(first.count)), first, "span \(span)")
            XCTAssertEqual(Set(labels).count, labels.count, "span \(span): \(labels)")
        }
        XCTAssertEqual(idtapFormatTime(59.96, fractionDigits: 1), "1:00.0")
        XCTAssertEqual(idtapFormatTime(61.25, fractionDigits: 2), "1:01.25")
    }

    func testMeterRulerNamesCyclesFirstAndHidesCrowdedLevels() {
        // Two cycles of 4 beats of 4 subdivisions, 1 s per beat.
        var ticks: [MeterRulerTick] = []
        for i in 0..<32 {
            let c = i / 16 + 1, b = (i % 16) / 4 + 1, sub = i % 4 + 1
            let level = i % 16 == 0 ? 0 : (i % 4 == 0 ? 1 : 2)
            ticks.append(MeterRulerTick(time: Double(i) * 0.25, level: level, label: level == 0 ? "\(c)" : level == 1 ? "\(c).\(b)" : "\(c).\(b).\(sub)"))
        }
        let rect = CGRect(x: 0, y: 0, width: 800, height: 20)
        let width: (String) -> CGFloat = { CGFloat($0.count) * 6 }
        // 8 s over 800 pt: subdivisions 25 pt apart are drawn but not named; beats and cycles are.
        let wide = idtapMeterRulerLayout(ticks, viewport: Viewport(timeStart: 0, timeEnd: 8, logFreqMin: 7, logFreqMax: 9), rect: rect, textWidth: width)
        XCTAssertEqual(wide.count, 32)
        XCTAssertEqual(wide.filter(\.labelled).map(\.tick.label), ["1", "1.2", "1.3", "1.4", "2", "2.2", "2.3", "2.4"])
        // 80 s over 800 pt: subdivisions (2.5 pt) are left out; the cycles keep their names.
        let far = idtapMeterRulerLayout(ticks, viewport: Viewport(timeStart: 0, timeEnd: 80, logFreqMin: 7, logFreqMax: 9), rect: rect, textWidth: width)
        XCTAssertFalse(far.contains { $0.tick.level == 2 })
        XCTAssertTrue(far.filter(\.labelled).map(\.tick.label).starts(with: ["1", "2"]))
    }

    func testTicksCoverTheWindowAtAReadableDensity() {
        for span in [2.0, 12.0, 90.0, 600.0, 1800.0] {
            let v = Viewport(timeStart: 33, timeEnd: 33 + span, logFreqMin: 7, logFreqMax: 9)
            let ticks = idtapTimeAxisTicks(viewport: v)
            XCTAssertGreaterThanOrEqual(ticks.count, 3, "span \(span)")
            XCTAssertLessThanOrEqual(ticks.count, 14, "span \(span)")
            for t in ticks {
                XCTAssertGreaterThanOrEqual(t.time, v.timeStart - 1e-6)
                XCTAssertLessThanOrEqual(t.time, v.timeEnd + 1e-6)
            }
        }
    }

    // MARK: - Selection-coloured glyphs

    func testGlyphsAndPhonemesFollowTheirTrajectorysSelection() {
        var style = CanvasStyle()
        style.trackColors = [CGColor.idtapHex("#204580")]
        style.selectedTrackColors = [CGColor.idtapHex("#4089ff")]
        let renderer = TimelineRenderer(style: style, flipped: false)
        let marker = DisplayMarker(kind: .pluck, time: 50, logFreq: 8, layer: 0, trajectoryID: "t1")
        let piece = DisplayPiece(duration: 100, markers: [marker])
        let cache = DisplayCache(piece: piece)

        func averageColor(selection: Set<String>) -> (Int, Int, Int) {
            let w = Int(bounds.width), h = Int(bounds.height)
            let ctx = makeBitmapContext(width: w, height: h)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(bounds)
            renderer.drawMarkers(in: ctx, rect: bounds, viewport: viewport, cache: cache, selection: selection)
            let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
            var r = 0, g = 0, b = 0, n = 0
            for i in stride(from: 0, to: w * h * 4, by: 4) where bytes[i + 2] < 250 || bytes[i] < 250 {
                r += Int(bytes[i]); g += Int(bytes[i + 1]); b += Int(bytes[i + 2]); n += 1
            }
            return n == 0 ? (255, 255, 255) : (r / n, g / n, b / n)
        }

        let unselected = averageColor(selection: [])
        let selected = averageColor(selection: ["t1"])
        XCTAssertGreaterThan(selected.2, unselected.2, "the selected pluck should be the lighter blue")
        XCTAssertGreaterThan(selected.0 + selected.1 + selected.2, unselected.0 + unselected.1 + unselected.2)
        // A marker Core did not attach to a trajectory never changes colour.
        let orphan = DisplayPiece(duration: 100,
                                  markers: [DisplayMarker(kind: .pluck, time: 50, logFreq: 8, layer: 0)])
        let orphanCache = DisplayCache(piece: orphan)
        func orphanColor(selection: Set<String>) -> (Int, Int, Int) {
            let w = Int(bounds.width), h = Int(bounds.height)
            let ctx = makeBitmapContext(width: w, height: h)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(bounds)
            renderer.drawMarkers(in: ctx, rect: bounds, viewport: viewport, cache: orphanCache, selection: selection)
            let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
            var r = 0, g = 0, b = 0, n = 0
            for i in stride(from: 0, to: w * h * 4, by: 4) where bytes[i + 2] < 250 || bytes[i] < 250 {
                r += Int(bytes[i]); g += Int(bytes[i + 1]); b += Int(bytes[i + 2]); n += 1
            }
            return n == 0 ? (255, 255, 255) : (r / n, g / n, b / n)
        }
        XCTAssertEqual(orphanColor(selection: []).2, orphanColor(selection: ["t1"]).2)
    }

    // MARK: - Tooltip

    func testTooltipSitsInAFixedCornerWhateverTheText() {
        let renderer = TimelineRenderer(flipped: false)
        let short = renderer.tooltipSize("S")
        let long = renderer.tooltipSize("Ma (komal), track 2\nphrase 14")
        XCTAssertGreaterThan(long.width, short.width)
        XCTAssertGreaterThan(long.height, short.height)   // two lines
        let view = makeView()
        // The default plate is white at 92 % over a white test canvas, so its edges leave almost
        // no ink; the dark style gives the plate something to be measured by.
        view.style = .dark
        view.tooltipCorner = .topTrailing
        view.tooltipText = "one"
        let inkA = tooltipInk(view)
        view.tooltipText = "one\ntwo"
        let inkB = tooltipInk(view)
        // The trailing edge is what is pinned; the plate grows inward and downward only.
        XCTAssertEqual(inkA.maxX, inkB.maxX, accuracy: 1)
        XCTAssertEqual(inkA.minY, inkB.minY, accuracy: 1)
        XCTAssertGreaterThan(inkB.height, inkA.height)
    }

    func testTooltipDisappearsWhenCleared() {
        let view = makeView()
        view.style = .dark
        view.tooltipText = "hover"
        XCTAssertGreaterThan(tooltipInk(view).width, 0)
        view.tooltipText = nil
        XCTAssertEqual(tooltipInk(view).width, 0)
        view.tooltipText = ""
        XCTAssertEqual(tooltipInk(view).width, 0)
    }

    /// Ink bounds of the tooltip plate alone: draw the view's contents twice, with and without
    /// the text, and take what changed.
    private func tooltipInk(_ view: TimelineView) -> CGRect {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        func pixels(_ text: String?) -> [UInt8] {
            let saved = view.tooltipText
            view.tooltipText = text
            let ctx = makeBitmapContext(width: w, height: h)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(view.bounds)
            view.drawContents(in: ctx, flipped: false)
            view.tooltipText = saved
            let base = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
            return Array(UnsafeBufferPointer(start: base, count: w * h * 4))
        }
        let without = pixels(nil)
        let with = pixels(view.tooltipText)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for row in 0..<h {
            for col in 0..<w {
                let i = (row * w + col) * 4
                if with[i] != without[i] || with[i + 1] != without[i + 1] || with[i + 2] != without[i + 2] {
                    minX = min(minX, col); maxX = max(maxX, col)
                    minY = min(minY, h - row - 1); maxY = max(maxY, h - row - 1)
                }
            }
        }
        guard maxX >= 0 else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

private extension TimelineView {
    /// press, move, release — the three calls a mouse or a finger makes.
    func simulateRegionDrag(fromX: CGFloat, toX: CGFloat, y: CGFloat = 200) {
        guard shouldStartRegionDragForTesting(at: CGPoint(x: fromX, y: y)) else { return }
        beginRegionDrag(at: CGPoint(x: fromX, y: y))
        updateRegionDrag(to: CGPoint(x: (fromX + toX) / 2, y: y))
        updateRegionDrag(to: CGPoint(x: toX, y: y))
        endRegionDrag(at: CGPoint(x: toX, y: y))
    }
}
