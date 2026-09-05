import XCTest
@testable import IDTAPCanvas
#if canImport(AppKit)
import AppKit

/// Pitch must go UP the screen, in every drawing path.
///
/// The layer path is the one that broke: `contentLayer.isGeometryFlipped = true` mirrored the
/// picture, so a rising phrase was drawn falling and the transcription disagreed with its own
/// audio. These tests drive the layer's delegate with the context Core Animation actually
/// supplies (top-left origin) and check that a rising trajectory rises.
final class OrientationTests: XCTestCase {
    private let w = 800, h = 400

    private func makeView() -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        view.viewport = Viewport(timeStart: 0, timeEnd: 30, logFreqMin: 7, logFreqMax: 10)
        let pts = (0...200).map { i -> SIMDPoint in
            let f = Double(i) / 200
            return SIMDPoint(t: 2 + f * 26, lf: 7.5 + f * 2)          // a straight rise
        }
        view.displayPiece = DisplayPiece(duration: 30, trajectories: [
            DisplayTrajectory(id: "rise", track: 0, string: 0, points: pts, trajectoryID: 1, isSilent: false)
        ], sargamLines: [], markers: [])
        view.layoutSubtreeIfNeeded()
        view.layout()
        return view
    }

    private func bitmap() -> CGContext {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx
    }

    /// Topmost row of trajectory ink in a column band; row 0 is the top of the picture.
    private func topInkRow(_ ctx: CGContext, xRange: Range<Int>) -> Int? {
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for row in 0..<h {
            for x in xRange {
                let i = (row * w + x) * 4
                let r = Int(data[i]), g = Int(data[i + 1]), b = Int(data[i + 2])
                if b > r + 40 && b > g + 20 { return row }
            }
        }
        return nil
    }

    private func assertRises(_ ctx: CGContext, _ label: String) {
        guard let left = topInkRow(ctx, xRange: 100..<160), let right = topInkRow(ctx, xRange: 640..<700) else {
            return XCTFail("\(label): the trajectory did not draw at all")
        }
        XCTAssertLessThan(right, left, "\(label): pitch drawn upside down (left row \(left), right row \(right))")
    }

    /// The path Core Animation uses on screen: a top-left-origin context handed to the layer
    /// delegate. The delegate is exercised directly so no flip of the harness can hide a flip
    /// in the view.
    func testLayerDelegateDrawsPitchUpward() throws {
        let view = makeView()
        let layer = try XCTUnwrap(view.contentLayerForTesting)
        let delegate = try XCTUnwrap(layer.delegate)
        let ctx = bitmap()
        ctx.translateBy(x: 0, y: CGFloat(h))     // what CA supplies: origin top-left, y down
        ctx.scaleBy(x: 1, y: -1)
        delegate.draw?(layer, in: ctx)
        assertRises(ctx, "layer delegate")
    }

    /// The bitmap path (snapshots, the overview strip): a plain y-up context, renderer flips.
    func testBitmapPathDrawsPitchUpward() {
        let view = makeView()
        let ctx = bitmap()
        view.drawContents(in: ctx, flipped: false, textMatrixFlipped: true)
        assertRises(ctx, "bitmap")
    }

    /// The layer must not be geometry-flipped: that is the mirror this suite exists to catch.
    func testContentLayerIsNotGeometryFlipped() throws {
        let layer = try XCTUnwrap(makeView().contentLayerForTesting)
        XCTAssertFalse(layer.isGeometryFlipped, "a geometry-flipped content layer mirrors the picture")
    }
}
#endif
