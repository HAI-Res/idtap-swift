import CoreGraphics
import XCTest
@testable import IDTAPCanvas

final class PathCacheTests: XCTestCase {

    func testCacheBuildsOnePathPerTrajectoryWithCorrectBounds() {
        let piece = makeSyntheticPiece(count: 50, pointsPer: 20, duration: 100)
        let cache = DisplayCache(piece: piece)
        XCTAssertEqual(cache.entries.count, 50)
        for entry in cache.entries {
            let pts = entry.trajectory.points
            XCTAssertEqual(entry.startTime, pts.first!.t, accuracy: 1e-9)
            XCTAssertEqual(entry.endTime, pts.last!.t, accuracy: 1e-9)
            XCTAssertEqual(Double(entry.bounds.minY), pts.map(\.lf).min()!, accuracy: 1e-9)
            XCTAssertFalse(entry.path.isEmpty)
        }
        // Sorted by start time.
        XCTAssertEqual(cache.entries.map(\.startTime), cache.entries.map(\.startTime).sorted())
    }

    func testCacheDropsDegenerateTrajectories() {
        let piece = DisplayPiece(duration: 10, trajectories: [
            DisplayTrajectory(id: "a", track: 0, string: 0, points: [], trajectoryID: 0, isSilent: false),
            DisplayTrajectory(id: "b", track: 0, string: 0, points: [SIMDPoint(t: 1, lf: 8)],
                              trajectoryID: 0, isSilent: false),
            DisplayTrajectory(id: "c", track: 0, string: 0,
                              points: [SIMDPoint(t: 1, lf: 8), SIMDPoint(t: 2, lf: 8.2)],
                              trajectoryID: 0, isSilent: false),
        ])
        XCTAssertEqual(DisplayCache(piece: piece).entries.map(\.trajectory.id), ["c"])
    }

    func testTimeIndexReturnsOnlyIntersectingEntries() {
        let piece = makeSyntheticPiece(count: 600, pointsPer: 10, duration: 600)
        let cache = DisplayCache(piece: piece)
        let indices = cache.entryIndices(from: 100, to: 130)
        let expected = cache.entries.enumerated().filter { $0.element.endTime >= 100 && $0.element.startTime <= 130 }
        XCTAssertEqual(indices, expected.map(\.offset))
        XCTAssertGreaterThan(indices.count, 5)
        XCTAssertLessThan(indices.count, 60)
        XCTAssertEqual(cache.entryIndices(from: 5000, to: 5100), [])
    }

    /// The brief's target: a five-minute window of a 3000-trajectory piece in under 8 ms.
    /// Timing is reported, never asserted — CI machines are not the M-series target.
    func testDrawWindowPerformance() {
        let piece = makeSyntheticPiece(count: 3000, pointsPer: 200, duration: 1800)
        let cache = DisplayCache(piece: piece)
        let rect = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let ctx = makeBitmapContext(width: 1600, height: 900)
        let viewport = Viewport(timeStart: 600, timeEnd: 900,   // 5 minutes
                                logFreqMin: log2(120), logFreqMax: log2(1200))
        let renderer = TimelineRenderer(flipped: false)
        let melograph = makeSyntheticMelograph(duration: 1800)
        let visible = cache.entryIndices(from: viewport.timeStart, to: viewport.timeEnd).count
        XCTAssertGreaterThan(visible, 400)

        var samples: [Double] = []
        for _ in 0..<10 {
            let t0 = Date()
            renderer.fillBackground(in: ctx, rect: rect)
            renderer.draw(in: ctx, rect: rect, viewport: viewport, cache: cache, melograph: melograph)
            samples.append(Date().timeIntervalSince(t0) * 1000)
        }
        let mean = samples.reduce(0, +) / Double(samples.count)
        print("[perf] 5-minute window: \(visible) trajectories of 3000, mean \(String(format: "%.2f", mean)) ms " +
              "(min \(String(format: "%.2f", samples.min()!)) ms) over \(samples.count) frames, 1600x900")
        // Debug builds are ~3x slower than the release numbers in HANDOFF.md; this bound only
        // catches an algorithmic regression, never a machine having a slow day.
        XCTAssertLessThan(mean, 200, "a redraw this slow means something is quadratic, not merely unoptimised")
    }

    func testFullPieceCacheBuildIsAffordable() {
        let piece = makeSyntheticPiece(count: 3000, pointsPer: 200, duration: 1800)
        let t0 = Date()
        let cache = DisplayCache(piece: piece)
        let ms = Date().timeIntervalSince(t0) * 1000
        print("[perf] cache build: 3000 trajectories x 200 points in \(String(format: "%.1f", ms)) ms")
        XCTAssertEqual(cache.entries.count, 3000)
    }
}

final class HitTestingTests: XCTestCase {

    private let rect = CGRect(x: 0, y: 0, width: 1000, height: 500)

    private func fixture() -> (DisplayCache, Viewport, DisplayTrajectory) {
        let cache = DisplayCache(piece: makeFlatPiece())
        let viewport = Viewport(timeStart: 0, timeEnd: 20, logFreqMin: log2(120), logFreqMax: log2(1200))
        return (cache, viewport, cache.entries[2].trajectory)
    }

    func testClickOnTrajectoryMidpointHits() {
        let (cache, viewport, traj) = fixture()
        let mid = traj.points[traj.points.count / 2]
        let point = viewport.point(time: mid.t, logFreq: mid.lf, in: rect)
        let tester = TimelineHitTester()
        XCTAssertEqual(tester.trajectory(at: point, in: rect, viewport: viewport, cache: cache)?.id, traj.id)
    }

    func testClickTwentyPointsAwayMisses() {
        let (cache, viewport, traj) = fixture()
        let mid = traj.points[traj.points.count / 2]
        let point = viewport.point(time: mid.t, logFreq: mid.lf, in: rect)
        let tester = TimelineHitTester()
        // 20 pt below the curve: outside the 10 pt stroke, and the neighbours are far in pitch.
        XCTAssertNil(tester.trajectory(at: CGPoint(x: point.x, y: point.y + 20),
                                       in: rect, viewport: viewport, cache: cache))
        XCTAssertNil(tester.trajectory(at: CGPoint(x: point.x, y: point.y - 20),
                                       in: rect, viewport: viewport, cache: cache))
    }

    func testEveryVisibleTrajectoryIsHittableAtItsMidpoint() {
        let (cache, viewport, _) = fixture()
        let tester = TimelineHitTester()
        for entry in cache.entries {
            let mid = entry.trajectory.points[entry.trajectory.points.count / 2]
            let p = viewport.point(time: mid.t, logFreq: mid.lf, in: rect)
            XCTAssertNotNil(tester.trajectory(at: p, in: rect, viewport: viewport, cache: cache),
                            "missed \(entry.trajectory.id)")
        }
    }

    func testHiddenTracksAreNotHittable() {
        let (cache, viewport, traj) = fixture()
        let mid = traj.points[traj.points.count / 2]
        let point = viewport.point(time: mid.t, logFreq: mid.lf, in: rect)
        var tester = TimelineHitTester()
        tester.hiddenTracks = [traj.track]
        XCTAssertNil(tester.trajectory(at: point, in: rect, viewport: viewport, cache: cache))
    }

    func testMarkerHitAndBackgroundCoordinates() {
        let (cache, viewport, _) = fixture()
        let marker = cache.markers.first { $0.kind == .pluck && $0.logFreq != nil }!
        let p = viewport.point(time: marker.time, logFreq: marker.logFreq!, in: rect)
        let tester = TimelineHitTester()
        XCTAssertEqual(tester.marker(at: p, in: rect, viewport: viewport, cache: cache)?.time, marker.time)
        // Empty space returns nothing, but the coordinates still convert.
        let empty = CGPoint(x: 500, y: 8)
        XCTAssertNil(tester.hit(at: empty, in: rect, viewport: viewport, cache: cache))
        XCTAssertEqual(viewport.time(forX: empty.x, in: rect), 10, accuracy: 1e-9)
    }
}


final class DecimationTests: XCTestCase {

    private let rect = CGRect(x: 0, y: 0, width: 1000, height: 500)

    /// Zoomed in — every sample lands in its own column — the envelope keeps all of them.
    func testNoDecimationWhenSamplesAreFarApart() {
        let renderer = TimelineRenderer(flipped: false)
        let viewport = Viewport(timeStart: 0, timeEnd: 4, logFreqMin: 7, logFreqMax: 8)
        var pts: [SIMDPoint] = []
        for j in 0..<50 { pts.append(SIMDPoint(t: Double(j) * 0.08, lf: 7.5 + 0.01 * Double(j % 5))) }
        var out: [CGPoint] = []
        renderer.testScreenPoints(pts, into: &out, rect: rect, viewport: viewport)
        XCTAssertEqual(out.count, pts.count)
        for (a, b) in zip(out, pts) {
            XCTAssertEqual(a.x, viewport.x(forTime: b.t, in: rect), accuracy: 1e-6)
            XCTAssertEqual(a.y, viewport.y(forLogFreq: b.lf, in: rect), accuracy: 1e-6)
        }
    }

    /// Zoomed out — 200 samples squeezed into a few points of width — the envelope collapses
    /// them per column while still covering the full pitch extent, which is what the eye sees.
    func testEnvelopeCoversTheSameExtentWithFarFewerPoints() {
        let renderer = TimelineRenderer(flipped: false)
        let viewport = Viewport(timeStart: 0, timeEnd: 600, logFreqMin: 7, logFreqMax: 9)
        var pts: [SIMDPoint] = []
        for j in 0..<200 {
            let u = Double(j) / 199
            pts.append(SIMDPoint(t: u * 1.2, lf: 8 + 0.4 * sin(u * 4 * .pi)))
        }
        var out: [CGPoint] = []
        renderer.testScreenPoints(pts, into: &out, rect: rect, viewport: viewport)
        XCTAssertLessThan(out.count, 12)
        XCTAssertGreaterThanOrEqual(out.count, 2)
        let ys = out.map(\.y)
        XCTAssertEqual(ys.min()!, viewport.y(forLogFreq: 8.4, in: rect), accuracy: 1.5)
        XCTAssertEqual(ys.max()!, viewport.y(forLogFreq: 7.6, in: rect), accuracy: 1.5)
        // x stays inside the trajectory's own span: the envelope never widens a note.
        XCTAssertGreaterThanOrEqual(out.map(\.x).min()!, viewport.x(forTime: 0, in: rect) - 0.01)
        XCTAssertLessThanOrEqual(out.map(\.x).max()!, viewport.x(forTime: 1.2, in: rect) + 0.01)
    }

    func testDecimationCanBeTurnedOff() {
        var renderer = TimelineRenderer(flipped: false)
        renderer.decimates = false
        let viewport = Viewport(timeStart: 0, timeEnd: 600, logFreqMin: 7, logFreqMax: 9)
        let pts = (0..<200).map { SIMDPoint(t: Double($0) / 199 * 1.2, lf: 8) }
        var out: [CGPoint] = []
        renderer.testScreenPoints(pts, into: &out, rect: rect, viewport: viewport)
        XCTAssertEqual(out.count, 200)
    }
}
