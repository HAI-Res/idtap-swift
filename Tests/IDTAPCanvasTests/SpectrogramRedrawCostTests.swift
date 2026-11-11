import XCTest
@testable import IDTAPCanvas

/// Scrolling redraws the timeline once per jump. With a long recording's spectrogram
/// (361 rows × 120 000 columns, about 43 MB) each redraw must stay cheap: nothing per redraw
/// may scale with the size of the whole matrix.
///
/// Compared with a recording a tenth as long at the same column density, so the visible work is
/// the same and only the matrix size differs: a ratio, not a time limit, so a slow or busy
/// machine (CI) doesn't fail it. A whole-matrix scan per redraw would be about 10×.
final class SpectrogramRedrawCostTests: XCTestCase {

    /// Median time of one scroll step (viewport change and redraw) over a matrix `seconds` long.
    private func redrawMedian(seconds: Double) -> Double {
        let rows = 361, cols = Int(seconds * 100)                   // 100 columns per second
        var bytes = Data(count: rows * cols)
        bytes.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: p.count, by: 97) { p[i] = UInt8(i % 251) }
        }
        let data = SpectrogramData(rows: rows, cols: cols, bytes: bytes,
                                   logFreqMin: log2(75), logFreqMax: log2(2400), duration: seconds)
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: seconds)
        var o = DisplayOptions(); o.spectrogram = true
        view.options = o
        view.spectrogram = data            // the one-time cost (upload, tiling) happens here
        view.viewport = Viewport(timeStart: 0, timeEnd: 10, logFreqMin: 7, logFreqMax: 10)
        view.redraw()

        var times: [Double] = []
        for i in 1...10 {                  // the same 10 s windows in both, inside the first 110 s
            let t0 = CFAbsoluteTimeGetCurrent()
            view.viewport = Viewport(timeStart: Double(i) * 10, timeEnd: Double(i) * 10 + 10, logFreqMin: 7, logFreqMax: 10)
            view.redraw()
            times.append(CFAbsoluteTimeGetCurrent() - t0)
        }
        return times.sorted()[times.count / 2]
    }

    func testRedrawCostDoesNotScaleWithTheWholeMatrix() throws {
        let small = redrawMedian(seconds: 120), large = redrawMedian(seconds: 1200)
        print("spectrogram redraw median: \(String(format: "%.2f", small * 1000)) ms for 2 min, \(String(format: "%.2f", large * 1000)) ms for 20 min")
        XCTAssertLessThan(large, 3 * small + 0.002, "20 min: \(large * 1000) ms per step, 2 min: \(small * 1000) ms")
    }
}
