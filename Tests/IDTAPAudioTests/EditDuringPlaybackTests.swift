import XCTest
@testable import IDTAPAudio
import IDTAPScore

/// An edit while playing hands the engine a new score. The note under the playhead must carry
/// on (and follow the new contour), not restart with a click or fall silent.
final class EditDuringPlaybackTests: XCTestCase {

    /// Plays `first` for `split` seconds, loads `second` while playing, plays on to `total`.
    private func renderWithSwap(_ first: Score, _ second: Score, split: Double, total: Double) throws -> [Float] {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: first)
        e.seek(to: 0)
        e.play()
        var out = e.renderOffline(duration: split, restart: false)
        e.load(score: second)
        out += e.renderOffline(duration: total - split, restart: false)
        return out
    }

    private func maxJump(_ out: [Float], _ r: Range<Int>) -> Float {
        zip(out[r], out[(r.lowerBound + 1)...]).map { abs($0 - $1) }.max() ?? 0
    }

    func testSitarNoteRingsOnThroughAnEdit() throws {
        let score = steadyScore(instrument: .sitar, hz: 220, duration: 2, pluckAt: 0.01, points: 201)
        let out = try renderWithSwap(score, score, split: 0.5, total: 1.0)
        XCTAssertTrue(allFinite(out))
        let swap = 24_000
        let before = rms(out[(swap - 1_920)..<swap])
        let after = rms(out[swap..<(swap + 1_920)])
        XCTAssertGreaterThan(before, 0.001, "the note should be sounding when the edit lands")
        XCTAssertGreaterThan(after, before * 0.7, "the plucked note was cut by the edit (before \(before), after \(after))")
        XCTAssertLessThanOrEqual(maxJump(out, (swap - 48)..<(swap + 48)),
                                 maxJump(out, (swap - 2_400)..<(swap - 480)) * 1.5, "a click at the edit")
    }

    func testSitarFollowsTheEditedPitch() throws {
        let a = steadyScore(instrument: .sitar, hz: 220, duration: 2, pluckAt: 0.01, points: 201)
        let b = steadyScore(instrument: .sitar, hz: 247, duration: 2, pluckAt: 0.01, points: 201)
        let out = try renderWithSwap(a, b, split: 0.4, total: 1.0)
        // Spectral peak: the autocorrelation locks onto the third subharmonic of a 247 Hz pluck.
        let f = spectralPeakHz(out, sampleRate: 48_000, from: 33_600, count: 8_192)
        XCTAssertLessThan(abs(cents(f, 247)), 30, "the ringing string should retune to the edit (got \(f) Hz)")
        XCTAssertGreaterThan(rms(out[33_600..<38_400]), 0.001, "and keep sounding")
    }

    func testVoiceCarriesOnThroughAnEdit() throws {
        let score = steadyScore(instrument: .vocalMale, hz: 220, duration: 2, points: 201, vowel: 0)
        let out = try renderWithSwap(score, score, split: 0.5, total: 1.0)
        let swap = 24_000
        let before = rms(out[(swap - 1_920)..<swap])
        let after = rms(out[swap..<(swap + 1_920)])
        XCTAssertGreaterThan(after, before * 0.7, "the voice dropped out at the edit (before \(before), after \(after))")
        XCTAssertLessThanOrEqual(maxJump(out, (swap - 48)..<(swap + 48)),
                                 maxJump(out, (swap - 2_400)..<(swap - 480)) * 1.5, "a click at the edit")
    }

    func testAChangedInstrumentationStillStartsClean() throws {
        let a = steadyScore(instrument: .sitar, hz: 220, duration: 2, pluckAt: 0.01, points: 201)
        let b = steadyScore(instrument: .sarangi, hz: 220, duration: 2, points: 201)
        let out = try renderWithSwap(a, b, split: 0.5, total: 1.0)
        XCTAssertTrue(allFinite(out))
        XCTAssertLessThan(peakLevel(out), 1.0)
    }
}
