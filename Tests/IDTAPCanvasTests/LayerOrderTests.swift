import XCTest
@testable import IDTAPCanvas
#if canImport(AppKit)
import AppKit

/// The transcription must be visible ABOVE the spectrogram layer. Renders the view's layer
/// tree (Metal excluded) and checks that trajectory pixels reach the composite.
final class LayerOrderTests: XCTestCase {
    func testTranscriptionLayerSitsAboveSpectrogramAndDraws() throws {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 800, height: 400))
        view.viewport = Viewport(timeStart: 0, timeEnd: 30, logFreqMin: 7, logFreqMax: 10)
        let pts = (0...100).map { i in SIMDPoint(t: 5 + Double(i) * 0.2, lf: 8.5 + 0.5 * sin(Double(i) / 8)) }
        view.displayPiece = DisplayPiece(duration: 30, trajectories: [
            DisplayTrajectory(id: "a", track: 0, string: 0, points: pts, trajectoryID: 1, isSilent: false)
        ], sargamLines: [SargamLine(logFreq: 8.5, label: "S", rank: 0)],
           markers: [DisplayMarker(kind: .sargamLabel, time: 5, logFreq: 8.5, text: "S", layer: 0, trajectoryID: "a")])
        view.spectrogram = SpectrogramData(rows: 4, cols: 8, bytes: Data(repeating: 200, count: 32),
                                           logFreqMin: 7, logFreqMax: 10, duration: 30)
        view.layoutSubtreeIfNeeded()
        view.layout()
        view.redraw()
        CATransaction.flush()

        let w = 800, h = 400
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        view.layer!.render(in: ctx)
        let img = ctx.makeImage()!
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IDTAP_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())
            .appendingPathComponent("layer-order.png")
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
            print("layer-order snapshot:", url.path)
        }
        // Count pixels that match the track colour family (blue-ish default) — must be > 0.
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var coloured = 0
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let r = Int(data[i]), g = Int(data[i + 1]), b = Int(data[i + 2])
            if b > r + 40 && b > g + 20 { coloured += 1 }
        }
        XCTAssertGreaterThan(coloured, 500, "no trajectory pixels reached the composite")
    }
}
#endif
