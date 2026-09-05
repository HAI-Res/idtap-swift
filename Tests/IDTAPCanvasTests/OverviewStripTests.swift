import CoreGraphics
import XCTest
@testable import IDTAPCanvas

/// The overview strip, moving a region as a whole, and section starts drawn as their own thing.
final class OverviewStripTests: XCTestCase {

    private let stripBounds = CGRect(x: 0, y: 0, width: 900, height: 72)

    private func makeStrip(duration: Double = 300) -> OverviewStripView {
        let strip = OverviewStripView(frame: stripBounds)
        var piece = makeSyntheticPiece(count: 120, pointsPer: 40, duration: duration, tracks: 2)
        piece.markers.append(DisplayMarker(kind: .sectionStart, time: duration / 3, text: "Alap"))
        strip.displayPiece = piece
        strip.viewport = Viewport(timeStart: 60, timeEnd: 90, logFreqMin: log2(120), logFreqMax: log2(1200))
        return strip
    }

    // MARK: - Geometry

    func testTheStripSpansTheWholePieceAndTheBoxMarksTheViewport() {
        let strip = makeStrip()
        XCTAssertEqual(strip.effectiveDuration, 300, accuracy: 1e-9)
        XCTAssertEqual(strip.stripViewport.timeStart, 0, accuracy: 1e-12)
        XCTAssertEqual(strip.stripViewport.timeEnd, 300, accuracy: 1e-9)
        let box = strip.boxRect(for: strip.viewport)
        XCTAssertEqual(box.minX, 900 * 60 / 300, accuracy: 0.5)     // 60 s of 300 s
        XCTAssertEqual(box.maxX, 900 * 90 / 300, accuracy: 0.5)
        XCTAssertGreaterThan(box.height, 0)
        XCTAssertLessThanOrEqual(box.height, stripBounds.height)
    }

    func testTheBoxJumpsWithTheViewportAndTheThumbnailIsNotRebuilt() throws {
        let strip = makeStrip()
        let first = try XCTUnwrap(strip.thumbnailImage(size: stripBounds.size))
        let before = strip.boxRect(for: strip.viewport)
        strip.viewport = Viewport(timeStart: 200, timeEnd: 230,
                                  logFreqMin: log2(120), logFreqMax: log2(1200))
        let after = strip.boxRect(for: strip.viewport)
        XCTAssertGreaterThan(after.minX, before.minX)
        XCTAssertEqual(after.width, before.width, accuracy: 0.5, "the box keeps its width")
        // Moving around the timeline must not cost a new thumbnail.
        XCTAssertTrue(strip.thumbnailImage(size: stripBounds.size) === first)
        // Changing the piece must.
        strip.displayPiece = makeSyntheticPiece(count: 10, pointsPer: 10, duration: 300)
        XCTAssertFalse(strip.thumbnailImage(size: stripBounds.size) === first)
    }

    func testTimeAtXIsClampedToThePiece() {
        let strip = makeStrip()
        XCTAssertEqual(strip.time(atX: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(strip.time(atX: 450), 150, accuracy: 1e-9)
        XCTAssertEqual(strip.time(atX: 900), 300, accuracy: 1e-9)
        XCTAssertEqual(strip.time(atX: -50), 0, accuracy: 1e-9)
        XCTAssertEqual(strip.time(atX: 2000), 300, accuracy: 1e-9)
    }

    // MARK: - Interaction

    func testAClickAwayFromTheBoxAsksForACentre() {
        let strip = makeStrip()
        var requested: [Double] = []
        strip.onCenterRequest = { requested.append($0) }
        XCTAssertFalse(strip.isOnBox(CGPoint(x: 600, y: 36)))
        strip.requestCenter(at: CGPoint(x: 600, y: 36))
        XCTAssertEqual(requested, [200])
    }

    func testDraggingTheBoxIsGhostUntilReleaseAndReportsItsCentre() {
        let strip = makeStrip()
        var requested: [Double] = []
        strip.onCenterRequest = { requested.append($0) }
        let start = CGPoint(x: strip.boxRect(for: strip.viewport).midX, y: 36)
        XCTAssertTrue(strip.isOnBox(start))
        let boxBefore = strip.boxRect(for: strip.viewport)
        strip.beginBoxDrag(at: start)
        strip.updateBoxDrag(to: CGPoint(x: start.x + 150, y: 36))
        strip.updateBoxDrag(to: CGPoint(x: start.x + 300, y: 36))
        XCTAssertTrue(requested.isEmpty, "nothing should be reported mid-drag")
        XCTAssertEqual(strip.boxRect(for: strip.viewport), boxBefore,
                       "the box may not move until the app pushes a new viewport")
        strip.endBoxDrag(at: CGPoint(x: start.x + 300, y: 36))
        XCTAssertEqual(requested.count, 1)
        // 300 pt of a 900 pt strip over 300 s is 100 s; the centre was 75 s.
        XCTAssertEqual(requested[0], 175, accuracy: 0.5)
    }

    func testABoxDragIsClampedAndCanBeCancelled() {
        let strip = makeStrip()
        var requested: [Double] = []
        strip.onCenterRequest = { requested.append($0) }
        let start = CGPoint(x: strip.boxRect(for: strip.viewport).midX, y: 36)
        strip.beginBoxDrag(at: start)
        strip.endBoxDrag(at: CGPoint(x: 5000, y: 36))
        XCTAssertEqual(requested.last!, 300 - 15, accuracy: 0.5, "clamped to the end of the piece")
        strip.beginBoxDrag(at: start)
        strip.endBoxDrag(at: CGPoint(x: -5000, y: 36))
        XCTAssertEqual(requested.last!, 15, accuracy: 0.5, "clamped to the start")
        let count = requested.count
        strip.beginBoxDrag(at: start)
        strip.updateBoxDrag(to: CGPoint(x: start.x + 200, y: 36))
        strip.endBoxDrag(at: CGPoint(x: start.x + 200, y: 36), cancelled: true)
        XCTAssertEqual(requested.count, count, "a cancelled drag reports nothing")
    }

    // MARK: - Thumbnail

    func testThumbnailDrawsThePieceAndTheSpectrogram() throws {
        let strip = makeStrip()
        strip.style = .dark
        let plain = try XCTUnwrap(strip.thumbnailImage(size: stripBounds.size))
        XCTAssertEqual(plain.width, 900)
        XCTAssertEqual(plain.height, 72)
        strip.spectrogram = makeMatrix(rows: 361, cols: 4000, duration: 300)
        let withMatrix = try XCTUnwrap(strip.thumbnailImage(size: stripBounds.size))
        XCTAssertFalse(withMatrix === plain, "adding a matrix must rebuild the thumbnail")
    }

    func testSpectrogramThumbnailKeepsPeaksAndCostsTheSameForALongRecording() throws {
        // A matrix that is silent except for one bright column: max-pooling must keep it, and a
        // mean would lose it. This is why the thumbnail max-pools.
        let rows = 64, cols = 8000
        var bytes = [UInt8](repeating: 10, count: rows * cols)
        for r in 20..<24 { bytes[r * cols + 4000] = 255 }
        let data = SpectrogramData(rows: rows, cols: cols, bytes: Data(bytes),
                                   logFreqMin: log2(75), logFreqMax: log2(2400), duration: 100)
        let shading = SpectrogramShading(power: 1, maxValue: 255, colormap: .greys)
        let image = try XCTUnwrap(SpectrogramThumbnail.makeImage(data: data, shading: shading,
                                                                 width: 200, height: 40))
        XCTAssertEqual(image.width, 200)
        // The bright column is at half the width; read the pixels back and check it is the
        // lightest part of the image (Greys maps high values to white... to black, in d3, so
        // compare against the surrounding cells rather than assuming a direction).
        let w = 200, h = 40
        let ctx = makeBitmapContext(width: w, height: h)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytesOut = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
        func luminance(x: Int, y: Int) -> Int {
            let i = ((h - y - 1) * w + x) * 4
            return Int(bytesOut[i]) + Int(bytesOut[i + 1]) + Int(bytesOut[i + 2])
        }
        // Compare whole columns rather than guessing which output row the peak landed in:
        // d3's Greys maps a high value to black, so the peak is the darkest pixel in its column.
        func darkest(x: Int) -> Int { (0..<h).map { luminance(x: x, y: $0) }.min()! }
        XCTAssertLessThan(darkest(x: 100), darkest(x: 20) - 100,
                          "the single bright column was averaged away instead of max-pooled")
    }

    func testSpectrogramThumbnailIsBoundedByTheOutputSize() {
        // 361 x 120,000 is a 30-minute recording; the thumbnail must not read all 43 million
        // bytes. Bounded sampling means this is quick even in a debug build.
        let data = makeMatrix(rows: 361, cols: 120_000, duration: 1800)
        let shading = SpectrogramShading(power: 1, maxValue: 255, colormap: .greys)
        let t0 = Date()
        let image = SpectrogramThumbnail.makeImage(data: data, shading: shading, width: 900, height: 72)
        let ms = Date().timeIntervalSince(t0) * 1000
        XCTAssertNotNil(image)
        print("[perf] spectrogram thumbnail 361x120,000 -> 900x72: \(String(format: "%.0f", ms)) ms (debug)")
        XCTAssertLessThan(ms, 4000, "the thumbnail is reading far more of the matrix than it should")
    }

    // MARK: - Region moved as a whole

    private func makeTimeline() -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.displayPiece = makeFlatPiece()
        view.limits = ViewportLimits(duration: 100)
        view.viewport = Viewport(timeStart: 0, timeEnd: 100, logFreqMin: 7, logFreqMax: 9)
        view.onRegionChange = { _ in }
        view.region = (20, 60)
        return view
    }

    func testTheMiddleOfARegionIsAGrabAndTheEdgesAreNot() {
        let view = makeTimeline()
        XCTAssertTrue(view.isInsideRegionBody(CGPoint(x: 400, y: 200)))
        XCTAssertFalse(view.isInsideRegionBody(CGPoint(x: 200, y: 200)), "that is the lower edge")
        XCTAssertFalse(view.isInsideRegionBody(CGPoint(x: 600, y: 200)), "that is the upper edge")
        XCTAssertFalse(view.isInsideRegionBody(CGPoint(x: 800, y: 200)), "outside the region")
        view.region = nil
        XCTAssertFalse(view.isInsideRegionBody(CGPoint(x: 400, y: 200)))
    }

    func testMovingARegionKeepsItsLengthAndReportsOnRelease() {
        let view = makeTimeline()
        var reported: [(Double, Double)?] = []
        view.onRegionChange = { reported.append($0) }
        view.beginRegionBodyDrag(at: CGPoint(x: 400, y: 200))       // 40 s, 20 s into the region
        view.updateRegionBodyDrag(to: CGPoint(x: 500, y: 200))
        XCTAssertTrue(idtapRegionsEqual(view.region, (20, 60)), "the region moved before release")
        XCTAssertTrue(reported.isEmpty)
        view.endRegionBodyDrag(at: CGPoint(x: 500, y: 200))         // +10 s
        XCTAssertEqual(reported.count, 1)
        XCTAssertTrue(idtapRegionsEqual(view.region, (30, 70)))
        XCTAssertEqual(reported.first??.1 ?? -1, 70, accuracy: 1e-9)
    }

    func testMovingARegionIsClampedToThePieceAndAnUnmovedDragIsANoOp() {
        let view = makeTimeline()
        var calls = 0
        view.onRegionChange = { _ in calls += 1 }
        view.beginRegionBodyDrag(at: CGPoint(x: 400, y: 200))
        view.endRegionBodyDrag(at: CGPoint(x: 990, y: 200))
        XCTAssertTrue(idtapRegionsEqual(view.region, (60, 100)), "clamped to the end of the piece")
        XCTAssertEqual(calls, 1)
        view.beginRegionBodyDrag(at: CGPoint(x: 700, y: 200))
        view.endRegionBodyDrag(at: CGPoint(x: 700, y: 200))
        XCTAssertEqual(calls, 1, "a drag that did not move reports nothing")
        view.beginRegionBodyDrag(at: CGPoint(x: 700, y: 200))
        view.updateRegionBodyDrag(to: CGPoint(x: 300, y: 200))
        view.endRegionBodyDrag(at: CGPoint(x: 300, y: 200), cancelled: true)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(idtapRegionsEqual(view.region, (60, 100)))
    }

    // MARK: - Section starts

    func testSectionStartIsHeavierThanAPhraseDivisionAndCarriesItsName() {
        let w = 400, h = 200
        let rect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        let viewport = Viewport(timeStart: 0, timeEnd: 40, logFreqMin: 7, logFreqMax: 9)
        func ink(_ marker: DisplayMarker) -> Int {
            let ctx = makeBitmapContext(width: w, height: h)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(rect)
            let renderer = TimelineRenderer(flipped: false)
            let cache = DisplayCache(piece: DisplayPiece(duration: 40, markers: [marker]))
            renderer.drawMarkers(in: ctx, rect: rect, viewport: viewport, cache: cache)
            let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
            var n = 0
            for i in stride(from: 0, to: w * h * 4, by: 4) where bytes[i] < 240 { n += 1 }
            return n
        }
        let division = ink(DisplayMarker(kind: .phraseDivision, time: 20))
        let section = ink(DisplayMarker(kind: .sectionStart, time: 20))
        let named = ink(DisplayMarker(kind: .sectionStart, time: 20, text: "Vilambit"))
        XCTAssertGreaterThan(division, 0)
        XCTAssertGreaterThan(section, division, "a section start is heavier and solid, not dashed")
        XCTAssertGreaterThan(named, section, "the section's name is drawn too")
        // The name flips to the left rather than running off the right edge.
        let atEdge = ink(DisplayMarker(kind: .sectionStart, time: 39.8, text: "Drut"))
        XCTAssertGreaterThan(atEdge, ink(DisplayMarker(kind: .sectionStart, time: 39.8)))
    }
}
