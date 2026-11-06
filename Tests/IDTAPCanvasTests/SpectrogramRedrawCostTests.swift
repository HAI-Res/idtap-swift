import XCTest
@testable import IDTAPCanvas

/// Scrolling redraws the timeline once per jump. With a long recording's spectrogram
/// (361 rows × 120 000 columns, about 43 MB) each redraw must stay cheap: nothing per redraw
/// may scale with the size of the whole matrix.
final class SpectrogramRedrawCostTests: XCTestCase {

    func testRedrawCostDoesNotScaleWithTheWholeMatrix() throws {
        let rows = 361, cols = 120_000
        var bytes = Data(count: rows * cols)
        bytes.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: p.count, by: 97) { p[i] = UInt8(i % 251) }
        }
        let data = SpectrogramData(rows: rows, cols: cols, bytes: bytes,
                                   logFreqMin: log2(75), logFreqMax: log2(2400), duration: 1200)
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: 1200)
        var o = DisplayOptions(); o.spectrogram = true
        view.options = o
        view.spectrogram = data            // the one-time cost (upload, tiling) happens here
        view.viewport = Viewport(timeStart: 0, timeEnd: 20, logFreqMin: 7, logFreqMax: 10)

        var times: [Double] = []
        for i in 1...10 {
            let t0 = CFAbsoluteTimeGetCurrent()
            view.viewport = Viewport(timeStart: Double(i) * 20, timeEnd: Double(i) * 20 + 20, logFreqMin: 7, logFreqMax: 10)
            view.redraw()
            times.append(CFAbsoluteTimeGetCurrent() - t0)
        }
        let median = times.sorted()[times.count / 2]
        print("spectrogram redraw median: \(String(format: "%.1f", median * 1000)) ms, max \(String(format: "%.1f", (times.max() ?? 0) * 1000)) ms")
        // Generous for a debug build on a shared machine; a whole-matrix scan per redraw is far above it.
        XCTAssertLessThan(median, 0.1, "one scroll step took \(median * 1000) ms")
    }
}
