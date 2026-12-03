// The sitar string: tuning, glides and articulation timing.
//
// The web app's Karplus-Strong quantises pitch twice over — an integer delay line and a loop
// filter whose own phase delay is ignored — which is worth up to ~30 cents near 900 Hz. These
// tests are the reason the port uses a fractional delay and compensates the filter.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class SitarTests: XCTestCase {

    func testSteadyPitchAt220() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sitar, hz: 220, duration: 2.0, pluckAt: 0.01))
        let out = e.renderOffline(duration: 2.0)
        XCTAssertTrue(allFinite(out))
        let f = spectralPeakHz(out, sampleRate: 48_000, from: 24_000, count: 32_768)
        XCTAssertEqual(cents(f, 220), 0, accuracy: 2, "measured \(f) Hz")
    }

    func testSteadyPitchAt880() throws {
        // The fractional-delay check: at 880 Hz the period is 54.5 samples, so a truncated
        // integer delay is out by up to half a sample — about 16 cents — before the loop
        // filter's own delay is even counted.
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sitar, hz: 880, duration: 2.0, pluckAt: 0.01))
        let out = e.renderOffline(duration: 2.0)
        XCTAssertTrue(allFinite(out))
        let f = spectralPeakHz(out, sampleRate: 48_000, from: 24_000, count: 32_768)
        XCTAssertEqual(cents(f, 880), 0, accuracy: 2, "measured \(f) Hz")
    }

    func testGlideMidpointPitch() throws {
        // 220 → 440 in log2 over one second: at the halfway point the pitch is the geometric
        // mean, 311.13 Hz, not the arithmetic 330.
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: glideScore(instrument: .sitar, fromHz: 220, toHz: 440, duration: 1.0, pluckAt: 0.005))
        let out = e.renderOffline(duration: 1.0)
        XCTAssertTrue(allFinite(out))
        let f = autocorrelationHz(out, sampleRate: 48_000, centerSeconds: 0.5)
        XCTAssertEqual(f, 311.127, accuracy: 311.127 * 0.01, "measured \(f) Hz")
    }

    func testPluckOnsetTiming() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sitar, hz: 220, duration: 1.0, pluckAt: 0.25))
        let out = e.renderOffline(duration: 1.0)
        let onset = try XCTUnwrap(firstOnsetSeconds(out, sampleRate: 48_000, relative: 0.01))
        XCTAssertEqual(onset, 0.25, accuracy: 0.001, "onset at \(onset) s")
    }

    func testNothingSoundsBeforeThePluck() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sitar, hz: 220, duration: 1.0, pluckAt: 0.25))
        let out = e.renderOffline(duration: 1.0)
        XCTAssertEqual(peakLevel(Array(out[0..<11_900])), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(peakLevel(out), 0.001)
    }

    /// A NaN control point (nothing Core emits, but nothing the engine should die of) holds the
    /// string instead of poisoning its delay line until the next seek.
    func testNaNControlPointDoesNotKillTheString() throws {
        var lf = [Float](repeating: lg(220), count: 201)
        lf[100] = .nan
        let seg = ScoreSegment(start: 0, duration: 2.0, logFreq: lf,
                               articulations: [ScoreArticulation(time: 0.05, kind: .pluck, amplitude: 0.5)],
                               vowel: nil, fromSilence: true, toSilence: true)
        let score = Score(duration: 2.0, tracks: [ScoreTrack(instrument: .sitar, instrumentationName: "Sitar",
                                                             strings: [ScoreString(segments: [seg])])])
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        let out = e.renderOffline(duration: 2.0)
        XCTAssertTrue(allFinite(out))
        XCTAssertGreaterThan(rms(out[60_000..<84_000]), 0.0005, "the string went silent after the NaN")
    }

    /// Core puts a note's pluck at the trajectory's start, which lies on the engine's 32-frame grid only by
    /// luck. A note that starts between two grid lines is entered a sub-block late, and its pluck used to be
    /// skipped as already past: the sitar track of a real piece was silent.
    func testANoteIsPluckedWhereverItStarts() throws {
        func score(noteAt at: Double) -> Score {
            let rest = ScoreSegment(start: 0, duration: at, silent: true, logFreq: [])
            let note = ScoreSegment(start: at, duration: 1, logFreq: [lg(220), lg(220)],
                                    articulations: [ScoreArticulation(time: at, kind: .pluck, amplitude: 0.5)],
                                    fromSilence: true, toSilence: true)
            return Score(duration: at + 1, tracks: [ScoreTrack(instrument: .sitar, instrumentationName: "Sitar",
                                                               strings: [ScoreString(segments: [rest, note])])])
        }
        for at in [0.5, 0.5 + 1.0 / 48_000, 0.50001, 0.5005, 0.5 + 31.0 / 48_000] {
            let e = try AudioEngine(sampleRate: 48_000)
            e.load(score: score(noteAt: at))
            let out = e.renderOffline(duration: 1.5)
            XCTAssertGreaterThan(rms(out[28_800..<67_200]), 0.01, "a note starting at \(at) s was not plucked")
            let onset = try XCTUnwrap(firstOnsetSeconds(out, sampleRate: 48_000))
            XCTAssertEqual(onset, at, accuracy: 0.002, "plucked at \(onset) s, the note starts at \(at)")
            // and only then: a seek into the note does not pluck it again
            e.seek(to: at + 0.3)
            e.play()
            XCTAssertEqual(peakLevel(e.renderOffline(duration: 0.5, restart: false)), 0, accuracy: 1e-9)
        }
    }
}
