import CoreGraphics
import ImageIO
import XCTest
@testable import IDTAPCanvas

/// #12: the zoomed-out shortcuts (narrow curves as a band, plucks grouped by colour) draw what
/// the plain path draws.
final class LevelOfDetailTests: XCTestCase {
    private func render(_ piece: DisplayPiece, span: Double, band: Bool, name: String) -> [UInt8] {
        let cache = DisplayCache(piece: piece)
        let (w, h) = (1200, 600)
        let ctx = makeBitmapContext(width: w, height: h)
        var r = TimelineRenderer(flipped: false)
        r.bandsNarrowCurves = band
        let vp = Viewport(timeStart: 0, timeEnd: span, logFreqMin: log2(120), logFreqMax: log2(1200))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        r.fillBackground(in: ctx, rect: rect)
        r.draw(in: ctx, rect: rect, viewport: vp, cache: cache)
        let img = ctx.makeImage()!
        let url = snapshotDirectory.appendingPathComponent("lod-\(name).png")
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        }
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: data, count: w * h * 4))
    }

    /// Share of pixels whose colour differs by more than a quarter in some channel.
    private func differing(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var n = 0
        for px in stride(from: 0, to: a.count, by: 4) {
            for c in 0..<3 where abs(Int(a[px + c]) - Int(b[px + c])) > 64 { n += 1; break }
        }
        return Double(n) / Double(a.count / 4)
    }

    func testBandedWholePieceLooksLikeTheStrokedOne() {
        let piece = makeSyntheticPiece(count: 3000, pointsPer: 200, duration: 1800)
        let banded = render(piece, span: 1800, band: true, name: "banded")
        let stroked = render(piece, span: 1800, band: false, name: "stroked")
        let d = differing(banded, stroked)
        XCTAssertLessThan(d, 0.02, "\(d * 100)% of pixels differ")
    }

    func testZoomedInDrawsNoBand() {
        // At 60 s across, every curve is wider than the band limit: the two paths are identical.
        let piece = makeSyntheticPiece(count: 300, pointsPer: 200, duration: 180)
        XCTAssertEqual(render(piece, span: 60, band: true, name: "in-banded"),
                       render(piece, span: 60, band: false, name: "in-stroked"))
    }
}
