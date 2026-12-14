// The linked voice (idtap-klatt at KLATT_COMMIT) plays rows whose frames are 225 samples apart: the 5 ms
// Klatt-parameter models write those (196 frames a second), the app's own front end writes 441 (10 ms).

import XCTest
import IdtapKlatt
import IDTAPScore
@testable import IDTAPAudio

final class KlattHopTests: XCTestCase {
    /// The rows of a one-note track from the front end (row-major, 70 x frames) and their frame count.
    private func noteRows() throws -> (rows: [Double], frames: Int) {
        let n = VocalPart.frameCount(duration: 1)
        var f0 = [Double](repeating: 0, count: n), gain = f0
        for k in VocalPart.frames(start: 0.1, end: 0.9, count: n)! { f0[k] = 220; gain[k] = 1 }
        let part = VocalPart(f0: f0, gain: gain, spans: [VocalSpan(start: 0.1, end: 0.9, vowel: "a")], female: false)
        let s = try XCTUnwrap(VocalStreamer.makeSinger(part, voice: nil))
        defer { idtap_klatt_sing_free(s) }
        let frames = idtap_klatt_sing_frames(s)
        var rows = [Double](repeating: 0, count: 70 * frames)
        XCTAssertEqual(rows.withUnsafeMutableBufferPointer { idtap_klatt_sing_rows(s, $0.baseAddress) }, 0)
        return (rows, frames)
    }

    private func play(_ s: OpaquePointer, _ n: Int) -> [Double] {
        var out = [Double](repeating: 0, count: n)
        out.withUnsafeMutableBufferPointer { _ = idtap_klatt_sing_render(s, $0.baseAddress, n) }
        return out
    }

    private func level(_ x: [Double], _ i0: Int, _ i1: Int) -> Double {
        (x[i0..<i1].reduce(0) { $0 + $1 * $1 } / Double(i1 - i0)).squareRoot()
    }

    func testRowsWith5msFramesPlayAtTheirOwnRate() throws {
        let (rows, frames) = try noteRows()
        let n = frames * 441
        let old = try XCTUnwrap(rows.withUnsafeBufferPointer { idtap_klatt_sing_from_rows($0.baseAddress, frames, 0) })
        let ten = try XCTUnwrap(rows.withUnsafeBufferPointer {
            idtap_klatt_sing_from_rows_hop($0.baseAddress, frames, 0, Int(IDTAP_KLATT_HOP)) })
        let five = try XCTUnwrap(rows.withUnsafeBufferPointer {
            idtap_klatt_sing_from_rows_hop($0.baseAddress, frames, 0, Int(IDTAP_KLATT_HOP_5MS)) })
        defer { for s in [old, ten, five] { idtap_klatt_sing_free(s) } }
        XCTAssertEqual(idtap_klatt_sing_hop(old), 441)
        XCTAssertEqual(idtap_klatt_sing_hop(ten), 441)
        XCTAssertEqual(idtap_klatt_sing_hop(five), 225)
        let a = play(old, n), b = play(ten, n), c = play(five, n)
        XCTAssertEqual(a, b, "a hop of 441 is the call without one")
        // the note is frames 10..<90: at 441 samples a frame it sounds from 0.1 to 0.9 s, at 225 from 0.051 to 0.459 s
        XCTAssertGreaterThan(level(a, 30 * 441, 80 * 441), 0.01)
        XCTAssertGreaterThan(level(c, 30 * 225, 80 * 225), 0.01)
        XCTAssertLessThan(level(c, 100 * 225 + 4410, n), 1e-4, "silent once its frames are over")
        XCTAssertGreaterThan(level(a, 100 * 225 + 4410, 80 * 441), 0.01)
    }
}
