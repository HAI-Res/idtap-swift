import CoreGraphics
import Metal
import XCTest
@testable import IDTAPCanvas

/// Layer-by-layer timings and the alternatives that were tried, kept because the conclusion
/// (per-trajectory strokes, never one merged path) is not obvious and would be re-litigated.
/// Run with: IDTAP_BENCH=1 swift test -c release --filter DrawingBenchmark
final class DrawingBenchmark: XCTestCase {
    func testLayerBreakdownAndStrokingStrategies() throws {
        guard ProcessInfo.processInfo.environment["IDTAP_BENCH"] != nil else { throw XCTSkip("bench") }
        let piece = makeSyntheticPiece(count: 3000, pointsPer: 200, duration: 1800)
        let cache = DisplayCache(piece: piece)
        let rect = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let ctx = makeBitmapContext(width: 1600, height: 900)
        let vp = Viewport(timeStart: 600, timeEnd: 900, logFreqMin: log2(120), logFreqMax: log2(1200))
        let r = TimelineRenderer(flipped: false)
        let mel = makeSyntheticMelograph(duration: 1800)
        func time(_ label: String, _ n: Int = 5, _ body: () -> Void) {
            var best = Double.infinity
            for _ in 0..<n { let t0 = Date(); body(); best = min(best, Date().timeIntervalSince(t0) * 1000) }
            print("[bench] \(label): \(String(format: "%.2f", best)) ms")
        }
        time("background") { r.fillBackground(in: ctx, rect: rect) }
        time("sargam") { r.drawSargamLines(in: ctx, rect: rect, viewport: vp, cache: cache) }
        time("melograph") { r.drawMelograph(in: ctx, rect: rect, viewport: vp, melograph: mel) }
        time("trajectories") { r.drawTrajectories(in: ctx, rect: rect, viewport: vp, cache: cache, selection: []) }
        time("markers") { r.drawMarkers(in: ctx, rect: rect, viewport: vp, cache: cache) }
        time("index only") { _ = cache.entryIndices(from: vp.timeStart, to: vp.timeEnd) }

        // Variant: per-trajectory stroke, one addLines call each.
        let indices = cache.entryIndices(from: vp.timeStart, to: vp.timeEnd)
        var pts: [[CGPoint]] = []
        for i in indices {
            let sx = rect.width / CGFloat(vp.timeSpan), sy = rect.height / CGFloat(vp.logFreqSpan)
            let x0 = rect.minX - CGFloat(vp.timeStart) * sx, y0 = rect.minY + CGFloat(vp.logFreqMax) * sy
            pts.append(cache.entries[i].trajectory.points.map {
                CGPoint(x: x0 + CGFloat($0.t) * sx, y: y0 - CGFloat($0.lf) * sy) })
        }
        print("[bench] total points: \(pts.reduce(0) { $0 + $1.count })")
        time("variant per-traj addLines+stroke") {
            ctx.setLineWidth(3); ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            for p in pts { ctx.addLines(between: p); ctx.strokePath() }
        }
        time("variant per-traj, square caps/joins") {
            ctx.setLineJoin(.miter); ctx.setLineCap(.butt)
            for p in pts { ctx.addLines(between: p); ctx.strokePath() }
            ctx.setLineJoin(.round); ctx.setLineCap(.round)
        }
        time("variant one big path") {
            let path = CGMutablePath()
            for p in pts { path.addLines(between: p) }
            ctx.addPath(path); ctx.strokePath()
        }
        var buf: [CGPoint] = []; buf.reserveCapacity(512)
        let renderer = TimelineRenderer(flipped: false)
        time("screenPoints only (no drawing)") {
            var total = 0
            for i in indices {
                renderer.testScreenPoints(cache.entries[i].trajectory.points, into: &buf, rect: rect, viewport: vp)
                total += buf.count
            }
            precondition(total > 0)
        }
        time("screenPoints + addLines + stroke") {
            ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); ctx.setLineWidth(3)
            for i in indices {
                renderer.testScreenPoints(cache.entries[i].trajectory.points, into: &buf, rect: rect, viewport: vp)
                ctx.addLines(between: buf); ctx.strokePath()
            }
        }
        let colors = (0..<8).map { CGColor(srgbRed: CGFloat($0)/8, green: 0.2, blue: 0.6, alpha: 1) }
        time("variant per-traj, 8 colours in groups") {
            for g in 0..<8 {
                ctx.setStrokeColor(colors[g]); ctx.setLineWidth(g % 2 == 0 ? 3 : 2)
                for (i, p) in pts.enumerated() where i % 8 == g { ctx.addLines(between: p); ctx.strokePath() }
            }
        }
        time("variant per-traj, width 2 only") {
            ctx.setLineWidth(2)
            for p in pts { ctx.addLines(between: p); ctx.strokePath() }
            ctx.setLineWidth(3)
        }
        time("variant per-traj, alpha 0.35") {
            ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.35))
            for p in pts { ctx.addLines(between: p); ctx.strokePath() }
        }
        time("variant 10-way batched paths") {
            var paths: [CGMutablePath] = (0..<10).map { _ in CGMutablePath() }
            for (i, p) in pts.enumerated() { paths[i % 10].addLines(between: p) }
            for path in paths { ctx.addPath(path); ctx.strokePath() }
        }
    }

    /// The numbers recorded in Sources/IDTAPCanvas/HANDOFF.md.
    /// Run with: IDTAP_BENCH=1 swift test -c release --filter DrawingBenchmark
    func testHandoffNumbers() throws {
        guard ProcessInfo.processInfo.environment["IDTAP_BENCH"] != nil else { throw XCTSkip("bench") }
        func best(_ label: String, _ n: Int = 7, _ body: () -> Void) {
            var t = Double.infinity
            for _ in 0..<n { let t0 = Date(); body(); t = min(t, Date().timeIntervalSince(t0) * 1000) }
            print("[handoff] \(label): \(String(format: "%.2f", t)) ms")
        }

        // A 30-minute piece: 3000 trajectories, 200 samples each, plus markers.
        let piece = makeSyntheticPiece(count: 3000, pointsPer: 200, duration: 1800)
        let t0 = Date()
        let cache = DisplayCache(piece: piece)
        print("[handoff] cache build (3000 trajectories x 200 samples, \(piece.markers.count) markers): " +
              "\(String(format: "%.1f", Date().timeIntervalSince(t0) * 1000)) ms")

        let rect = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let ctx = makeBitmapContext(width: 1600, height: 900)
        let renderer = TimelineRenderer(flipped: false)
        let melograph = makeSyntheticMelograph(duration: 1800, chunks: 400)
        let windows: [(String, Viewport)] = [
            ("30 s window", Viewport(timeStart: 600, timeEnd: 630, logFreqMin: log2(120), logFreqMax: log2(1200))),
            ("5 min window", Viewport(timeStart: 600, timeEnd: 900, logFreqMin: log2(120), logFreqMax: log2(1200))),
            ("whole 30 min", Viewport(timeStart: 0, timeEnd: 1800, logFreqMin: log2(75), logFreqMax: log2(2400))),
        ]
        for (label, vp) in windows {
            let visible = cache.entryIndices(from: vp.timeStart, to: vp.timeEnd).count
            best("transcription frame, \(label) (\(visible) trajectories)") {
                renderer.fillBackground(in: ctx, rect: rect)
                renderer.draw(in: ctx, rect: rect, viewport: vp, cache: cache, melograph: melograph)
            }
        }

        // Where the 5-minute frame's time goes.
        let vp = windows[1].1
        best("  ... sargam lines") { renderer.drawSargamLines(in: ctx, rect: rect, viewport: vp, cache: cache) }
        best("  ... melograph (400 chunks)") { renderer.drawMelograph(in: ctx, rect: rect, viewport: vp, melograph: melograph) }
        best("  ... trajectories") { renderer.drawTrajectories(in: ctx, rect: rect, viewport: vp, cache: cache, selection: []) }
        best("  ... markers") { renderer.drawMarkers(in: ctx, rect: rect, viewport: vp, cache: cache) }

        let full = windows[2].1
        best("  ... whole-piece trajectories") { renderer.drawTrajectories(in: ctx, rect: rect, viewport: full, cache: cache, selection: []) }
        best("  ... whole-piece markers") { renderer.drawMarkers(in: ctx, rect: rect, viewport: full, cache: cache) }
        best("  ... whole-piece melograph") { renderer.drawMelograph(in: ctx, rect: rect, viewport: full, melograph: melograph) }

        // Spectrogram: the real shape, 361 x 120,000 (a 30-minute recording).
        guard let spectro = SpectrogramRenderer() else { throw XCTSkip("no Metal device") }
        let matrix = makeMatrix(rows: 361, cols: 120_000, duration: 1800)
        let upload = Date()
        spectro.setData(matrix)
        print("[handoff] spectrogram upload (361 x 120,000 = \(361 * 120_000 / 1_048_576) MB, " +
              "\(spectro.tileCount) tiles): \(String(format: "%.0f", Date().timeIntervalSince(upload) * 1000)) ms")
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                            width: 1600, height: 900, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let target = try XCTUnwrap(spectro.device.makeTexture(descriptor: desc))
        let shading = SpectrogramShading(power: 0.8, maxValue: 255, colormap: .magma)
        for (label, vp) in windows {
            best("spectrogram redraw, \(label)") {
                _ = spectro.render(into: target, viewport: vp, shading: shading)
            }
        }
        var panned = windows[1].1
        best("spectrogram redraw while stepping (pan)") {
            panned = panned.scrolled(byFraction: 0.85, limits: ViewportLimits(duration: 1800))
            _ = spectro.render(into: target, viewport: panned, shading: shading)
        }
    }
}

/// #12: zooming with the whole piece on screen, layer by layer.
/// Run with: IDTAP_BENCH=1 swift test -c release --filter WholePieceBenchmark
final class WholePieceBenchmark: XCTestCase {
    func testWholePieceLayers() throws {
        guard ProcessInfo.processInfo.environment["IDTAP_BENCH"] != nil else { throw XCTSkip("bench") }
        let piece = makeSyntheticPiece(count: 3000, pointsPer: 200, duration: 1800)
        let cache = DisplayCache(piece: piece)
        let rect = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let ctx = makeBitmapContext(width: 1600, height: 900)
        let r = TimelineRenderer(flipped: false)
        for span in [1800.0, 900, 300] {
            let vp = Viewport(timeStart: 0, timeEnd: span, logFreqMin: log2(120), logFreqMax: log2(1200))
            func time(_ label: String, _ body: () -> Void) {
                var best = Double.infinity
                for _ in 0..<5 { let t0 = Date(); body(); best = min(best, Date().timeIntervalSince(t0) * 1000) }
                print("[bench] span \(Int(span)) s \(label): \(String(format: "%.2f", best)) ms")
            }
            time("sargam") { r.drawSargamLines(in: ctx, rect: rect, viewport: vp, cache: cache) }
            time("trajectories") { r.drawTrajectories(in: ctx, rect: rect, viewport: vp, cache: cache, selection: []) }
            time("markers") { r.drawMarkers(in: ctx, rect: rect, viewport: vp, cache: cache) }
            var buf: [CGPoint] = []
            let idx = cache.entryIndices(from: vp.timeStart, to: vp.timeEnd)
            time("screenPoints only") {
                for i in idx { r.testScreenPoints(cache.entries[i].trajectory.points, into: &buf, rect: rect, viewport: vp) }
            }
        }
    }
}
