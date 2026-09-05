// Transport: looping, speed, seeking, and the determinism that makes a loop usable.
//
// A loop wrap is a transport jump, so the engine resets its voices at the wrap exactly as it
// does on a seek — which is also what the web app does, since it reschedules every synth when a
// loop restarts. That is what makes one pass of a loop reproduce the pass before it sample for
// sample; without it a ringing string would smear across the seam and no two passes would agree.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class TransportTests: XCTestCase {

    /// A two-second score with plucks inside the loop region, so a pass has something to render.
    private func loopableScore() -> Score {
        let seg = ScoreSegment(start: 0, duration: 2.0,
                               logFreq: [Float](repeating: lg(220), count: 401),
                               articulations: [
                                   ScoreArticulation(time: 0.55, kind: .pluck, amplitude: 0.5),
                                   ScoreArticulation(time: 0.80, kind: .pluck, amplitude: 0.4),
                               ],
                               fromSilence: true, toSilence: true)
        return Score(duration: 2.0,
                     tracks: [ScoreTrack(instrument: .sitar, instrumentationName: "Sitar",
                                         strings: [ScoreString(segments: [seg])])])
    }

    func testMusicalTimeStaysInsideTheLoop() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: loopableScore())
        e.setLoop(enabled: true, start: 0.5, end: 1.0)
        e.seek(to: 0)
        e.play()

        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)
        var entered = false
        var blocks = 0
        while blocks < 3 * 48_000 / 512 {
            e.render(left: &l, right: &r, frames: 512)
            let t = e.musicalTime
            if t >= 0.5 { entered = true }
            if entered {
                XCTAssertGreaterThanOrEqual(t, 0.5, "musical time left the loop at \(t)")
                XCTAssertLessThanOrEqual(t, 1.0 + 1e-9, "musical time left the loop at \(t)")
            }
            blocks += 1
        }
        e.pause()
        XCTAssertTrue(entered)
    }

    func testLoopPassesAreIdentical() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: loopableScore())
        e.setLoop(enabled: true, start: 0.5, end: 1.0)
        let out = e.renderOffline(duration: 3.0)

        // Playback runs 0 → 1.0 s, then repeats [0.5, 1.0) forever. The first complete pass is
        // output samples [48000, 72000), the second [72000, 96000).
        let passOne = Array(out[48_000..<72_000])
        let passTwo = Array(out[72_000..<96_000])
        XCTAssertGreaterThan(rms(passOne[...]), 0.001, "the loop region is silent")
        var maxDiff: Float = 0
        for i in 0..<passOne.count { maxDiff = max(maxDiff, abs(passOne[i] - passTwo[i])) }
        XCTAssertLessThan(maxDiff, 1e-4, "loop passes differ by \(maxDiff)")
    }

    func testRenderIsIndependentOfBlockSize() throws {
        // Sub-blocks are anchored to musical time and every continuous parameter is evaluated
        // over the whole 32-frame musical cell rather than over the slice of it a given buffer
        // size happens to render. So the device — whatever buffer it hands us — and the offline
        // renderer must agree bit for bit, not merely closely.
        let score = glideScore(instrument: .sitar, fromHz: 220, toHz: 440, duration: 0.5, pluckAt: 0.01)
        let reference: [Float] = try {
            let e = try AudioEngine(sampleRate: 48_000)
            e.load(score: score)
            return e.renderOffline(duration: 0.5, blockFrames: 512)
        }()
        for blockFrames in [1, 7, 32, 64, 337, 480, 1024] {
            let e = try AudioEngine(sampleRate: 48_000)
            e.load(score: score)
            let other = e.renderOffline(duration: 0.5, blockFrames: blockFrames)
            var maxDiff: Float = 0
            for i in 0..<reference.count { maxDiff = max(maxDiff, abs(reference[i] - other[i])) }
            XCTAssertEqual(maxDiff, 0, "a buffer of \(blockFrames) changed the render by \(maxDiff)")
        }
    }

    /// The same, for a voice whose state is a filter cascade rather than a delay line, and for
    /// one whose noise is drawn per sample.
    func testBlockSizeIndependenceHoldsForEveryVoice() throws {
        for instrument in [ScoreInstrument.sitar, .sarangi, .vocalMale] {
            let score = glideScore(instrument: instrument, fromHz: 180, toHz: 260,
                                   duration: 0.4, pluckAt: 0.01, vowel: 2)
            let reference: [Float] = try {
                let e = try AudioEngine(sampleRate: 48_000)
                e.load(score: score)
                return e.renderOffline(duration: 0.4, blockFrames: 512)
            }()
            for blockFrames in [13, 100, 337] {
                let e = try AudioEngine(sampleRate: 48_000)
                e.load(score: score)
                let other = e.renderOffline(duration: 0.4, blockFrames: blockFrames)
                var maxDiff: Float = 0
                for i in 0..<reference.count { maxDiff = max(maxDiff, abs(reference[i] - other[i])) }
                XCTAssertEqual(maxDiff, 0,
                               "\(instrument) with a buffer of \(blockFrames): \(maxDiff)")
            }
        }
    }

    func testHalfSpeedStretchesTheGlide() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: glideScore(instrument: .sitar, fromHz: 220, toHz: 440, duration: 1.0, pluckAt: 0.005))
        e.speed = 0.5
        let out = e.renderOffline(duration: 2.0)
        XCTAssertTrue(allFinite(out))
        // One second of output is half a second of musical time: the geometric midpoint again.
        let f = autocorrelationHz(out, sampleRate: 48_000, centerSeconds: 1.0)
        XCTAssertEqual(f, 311.127, accuracy: 311.127 * 0.01, "measured \(f) Hz")
        XCTAssertEqual(e.musicalTime, 1.0, accuracy: 1e-6)
    }

    func testSeekMovesMusicalTimeAndTheCursors() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sitar, hz: 220, duration: 4.0, pluckAt: 3.0))
        e.seek(to: 2.9)
        XCTAssertEqual(e.musicalTime, 2.9, accuracy: 1e-9)
        e.play()
        let out = e.renderOffline(duration: 0.5, restart: false)
        e.pause()
        // The pluck at 3.0 s is 0.1 s into this render.
        let onset = try XCTUnwrap(firstOnsetSeconds(out, sampleRate: 48_000, relative: 0.01))
        XCTAssertEqual(onset, 0.1, accuracy: 0.002, "onset at \(onset) s")
    }

    func testTranspositionRaisesThePitch() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sitar, hz: 220, duration: 2.0, pluckAt: 0.01))
        e.transpositionCents = 700
        let out = e.renderOffline(duration: 2.0)
        let f = spectralPeakHz(out, sampleRate: 48_000, from: 24_000, count: 32_768)
        XCTAssertEqual(cents(f, 220 * pow(2, 700.0 / 1200)), 0, accuracy: 2, "measured \(f) Hz")
    }

    func testPausedTransportHoldsItsPosition() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sitar, hz: 220, duration: 2.0, pluckAt: 0.01))
        e.seek(to: 0.75)
        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)
        for _ in 0..<20 { e.render(left: &l, right: &r, frames: 512) }
        XCTAssertEqual(e.musicalTime, 0.75, accuracy: 1e-9)
        XCTAssertFalse(e.isPlaying)
    }
}
