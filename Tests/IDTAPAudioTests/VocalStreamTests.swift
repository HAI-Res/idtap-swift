// The vocal voice through the transport. The voice (idtap-klatt) is rendered ahead of the playhead into a
// ring per vocal track (VocalStreamer) with speed and transposition baked in, so a seek, a loop wrap, a speed
// or transposition change and an edit each have to restart that stream in the right place.

import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

final class VocalStreamTests: XCTestCase {
    private let sr = 48_000.0

    /// One note on `a` from `start` to `end` at `hz`, in a track of `total` seconds.
    private func note(_ start: Double, _ end: Double, hz: Double = 220, total: Double = 2) -> Score {
        var score = steadyScore(instrument: .vocalMale, hz: hz, duration: total, points: 2, vowel: 0)
        let n = VocalPart.frameCount(duration: total)
        var f0 = [Double](repeating: 0, count: n), gain = f0
        for k in VocalPart.frames(start: start, end: end, count: n)! { f0[k] = hz; gain[k] = 1 }
        score.tracks[0].vocal = VocalPart(f0: f0, gain: gain, spans: [VocalSpan(start: start, end: end, vowel: "a")],
                                          female: false)
        return score
    }

    private func level(_ x: [Float], _ t0: Double, _ t1: Double) -> Double {
        rms(x[Int(t0 * sr)..<min(x.count, Int(t1 * sr))])
    }

    /// The pitch around `t` (the search starts above 150 Hz: the autocorrelation can prefer the octave below).
    private func pitch(_ x: [Float], _ t: Double) -> Double {
        autocorrelationHz(x, sampleRate: sr, centerSeconds: t, minHz: 150)
    }

    func testARenderIsRepeatable() throws {
        let a = try AudioEngine(sampleRate: sr), b = try AudioEngine(sampleRate: sr)
        a.load(score: note(0.2, 0.9, total: 1)); b.load(score: note(0.2, 0.9, total: 1))
        let x = a.renderOffline(duration: 1)
        XCTAssertEqual(x, b.renderOffline(duration: 1))
        XCTAssertEqual(x, a.renderOffline(duration: 1), "and again on the same engine")
        XCTAssertGreaterThan(level(x, 0.4, 0.8), 0.01)
    }

    func testTheNoteSoundsWhereTheTrackPutsIt() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.5, 1.0))
        let x = e.renderOffline(duration: 1.5)
        XCTAssertLessThan(level(x, 0.05, 0.48), 1e-5)
        XCTAssertGreaterThan(level(x, 0.6, 0.95), 0.01)
        XCTAssertLessThan(level(x, 1.15, 1.45), 1e-4)
        XCTAssertLessThan(abs(cents(pitch(x, 0.8), 220)), 15)
    }

    func testASeekLandsInsideTheNote() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.5, 1.0))
        _ = e.renderOffline(duration: 0.2)
        e.seek(to: 0.7)
        e.play()
        let x = e.renderOffline(duration: 0.5, restart: false)
        XCTAssertGreaterThan(level(x, 0.02, 0.25), 0.01, "sounding straight after the seek")
        XCTAssertLessThan(level(x, 0.4, 0.5), 1e-4, "and over when the note is (0.3 s later)")
        e.seek(to: 0.1)
        let y = e.renderOffline(duration: 0.3, restart: false)
        XCTAssertLessThan(level(y, 0.02, 0.3), 1e-5, "nothing left over from before the seek")
    }

    func testEveryLoopPassSingsTheSame() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.6, 0.9))
        e.setLoop(enabled: true, start: 0.5, end: 1.0)
        let x = e.renderOffline(duration: 3)
        // 0 → 1.0 s, then [0.5, 1.0) again: passes start at output 1.0, 1.5, 2.0, 2.5 s.
        var passes: [Double] = []
        for p in [1.0, 1.5, 2.0, 2.5] {
            XCTAssertLessThan(level(x, p + 0.01, p + 0.09), 1e-4, "the rest before the note, pass at \(p)")
            passes.append(level(x, p + 0.15, p + 0.38))
        }
        for v in passes {
            XCTAssertGreaterThan(v, 0.01)
            XCTAssertEqual(v, passes[0], accuracy: passes[0] * 0.1)
        }
    }

    func testHalfSpeedTakesTwiceAsLongAtTheSamePitch() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.5, 1.0))
        e.speed = 0.5
        let x = e.renderOffline(duration: 2.5)
        XCTAssertLessThan(level(x, 0.1, 0.95), 1e-5)
        XCTAssertGreaterThan(level(x, 1.2, 1.9), 0.01)
        XCTAssertLessThan(level(x, 2.25, 2.5), 1e-4)
        XCTAssertLessThan(abs(cents(pitch(x, 1.5), 220)), 15)
    }

    func testTranspositionMovesThePitchAndNotTheTime() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.5, 1.0))
        e.transpositionCents = 700
        let x = e.renderOffline(duration: 1.5)
        XCTAssertLessThan(level(x, 0.05, 0.48), 1e-5)
        XCTAssertLessThan(abs(cents(pitch(x, 0.8), 220) - 700), 15)
    }

    func testASpeedChangeWhilePlayingKeepsThePlace() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.5, 1.0))
        let a = e.renderOffline(duration: 0.25)                       // musical 0 → 0.25
        e.speed = 0.5
        e.play()
        let b = e.renderOffline(duration: 1.0, restart: false)        // musical 0.25 → 0.75: the note starts 0.5 s in
        XCTAssertLessThan(level(a, 0.05, 0.25), 1e-5)
        XCTAssertLessThan(level(b, 0.02, 0.45), 1e-4)
        XCTAssertGreaterThan(level(b, 0.6, 0.95), 0.01)
    }

    func testAnEditIsSungFromThePlayhead() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.1, 1.9, hz: 220))
        _ = e.renderOffline(duration: 0.5)
        e.load(score: note(0.1, 1.9, hz: 330))
        e.play()
        let x = e.renderOffline(duration: 0.5, restart: false)
        XCTAssertGreaterThan(level(x, 0.05, 0.45), 0.01)
        XCTAssertLessThan(abs(cents(pitch(x, 0.3), 330)), 15)
    }

    /// The way a device runs it: the voice rendered ahead by its own thread while the engine is pulled in real
    /// time. After the first few blocks of a start or a seek (the ring is empty until the thread has filled
    /// it) the note has to be there without a gap.
    func testTheStreamingThreadKeepsAheadOfTheEngine() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: note(0.0, 4.0, total: 4))
        e.vocal.start()
        defer { e.vocal.stop() }
        var l = [Float](repeating: 0, count: 512), r = l
        var out: [Float] = []
        func pull(_ seconds: Double) {
            // One block per block's worth of time, as a device asks for them. When this thread is held up
            // (a busy CI machine) the next block is due a full block later: a device never asks for the
            // blocks it missed in one burst, and a burst would outrun the streaming thread.
            let block = 512 / sr
            var due = Date().addingTimeInterval(block)
            let blocks = Int(seconds * sr / 512)
            for _ in 0..<blocks {
                l.withUnsafeMutableBufferPointer { lp in
                    r.withUnsafeMutableBufferPointer { rp in e.renderRaw(lp.baseAddress!, rp.baseAddress!, 512) }
                }
                out.append(contentsOf: l)
                let wait = due.timeIntervalSinceNow
                if wait > 0 { usleep(UInt32(wait * 1e6)) }
                // Keep to the timeline through ordinary jitter; only a stall of more than a block moves it.
                if Date() > due.addingTimeInterval(block) { due = Date() }
                due = due.addingTimeInterval(block)
            }
        }
        e.seek(to: 0.2)
        e.play()
        pull(0.8)
        let seekAt = Double(out.count) / sr
        e.seek(to: 2.0)
        pull(0.8)
        e.pause()
        func gaps(_ from: Double, _ to: Double) -> Int {
            stride(from: from, to: to - 0.02, by: 0.02).filter { level(out, $0, $0 + 0.02) < 0.003 }.count
        }
        XCTAssertEqual(gaps(0.15, seekAt), 0, "a dropout while playing")
        XCTAssertEqual(gaps(seekAt + 0.15, seekAt + 0.75), 0, "a dropout after the seek")
    }
}
