// Leaving one vocal stream for another without a hole or a click.
//
// A jump (seek, loop change, rate change) fades the stream it leaves out over 5 ms and empties the rings, so
// the voice's writer can fill them for the new place at once, also while paused. New material at the same
// place (an edit, a voice preset) is different: the track goes on playing the old stream until the new one
// has arrived, then crossfades. The writer keeps a stream to half the ring so the new one fits beside it.

import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

final class VocalHandoverTests: XCTestCase {
    private let sr = 48_000.0

    private func part(_ notes: [(Double, Double, Double)], total: Double, vowel: String = "a") -> VocalPart {
        let n = VocalPart.frameCount(duration: total)
        var f0 = [Double](repeating: 0, count: n), gain = f0
        var spans: [VocalSpan] = []
        for (start, end, hz) in notes {
            for k in VocalPart.frames(start: start, end: end, count: n)! { f0[k] = hz; gain[k] = 1 }
            spans.append(VocalSpan(start: start, end: end, vowel: vowel))
        }
        return VocalPart(f0: f0, gain: gain, spans: spans, female: false)
    }

    private func score(_ parts: [VocalPart], total: Double) -> Score {
        var s = steadyScore(instrument: .vocalMale, hz: 220, duration: total, points: 2, vowel: 0)
        s.tracks[0].vocal = parts[0]
        for p in parts.dropFirst() { var t = s.tracks[0]; t.vocal = p; s.tracks.append(t) }
        return s
    }

    private func level(_ x: [Float], _ t0: Double, _ t1: Double) -> Double {
        rms(x[Int(t0 * sr)..<min(x.count, Int(t1 * sr))])
    }
    private func maxStep(_ x: [Float], _ t0: Double, _ t1: Double) -> Float {
        var m: Float = 0
        for i in max(1, Int(t0 * sr))..<min(x.count, Int(t1 * sr)) { m = max(m, abs(x[i] - x[i - 1])) }
        return m
    }
    /// Start playing from `at` and keep the transport running (renderOffline's own restart pauses at the end).
    private func playing(_ e: AudioEngine, from at: Double = 0, for seconds: Double) -> [Float] {
        e.seek(to: at); e.play()
        return e.renderOffline(duration: seconds, restart: false)
    }

    func testASeekWhilePausedIsSungFromTheFirstBlock() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score([part([(0.2, 3.8, 220)], total: 4)], total: 4))
        _ = playing(e, for: 0.6)
        e.pause()
        _ = e.renderOffline(duration: 0.1, restart: false)
        e.seek(to: 2.0)                                                // the rings still hold the stream from 0.6 s on
        XCTAssertEqual(peakLevel(e.renderOffline(duration: 0.1, restart: false)), 0, "sound while paused")
        e.play()
        let x = e.renderOffline(duration: 0.3, restart: false)
        // in after the 5 ms fade, not after a block of silence
        XCTAssertGreaterThan(level(x, 0.006, 0.016), 0.7 * level(x, 0.1, 0.25), "the voice came in late after Play")
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 0.15, minHz: 150), 220)), 15)
    }

    func testASeekWhilePlayingFadesTheOldPlaceOut() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score([part([(0.2, 1.8, 220)], total: 4)], total: 4))
        let a = playing(e, for: 1.0)
        e.seek(to: 3.0)                                                // into silence
        let b = e.renderOffline(duration: 0.2, restart: false)
        XCTAssertGreaterThan(level(b, 0, 0.002), 0.2 * level(a, 0.9, 1.0), "the note was cut, not faded")
        XCTAssertLessThanOrEqual(maxStep(a + b, 0.999, 1.006), maxStep(a, 0.8, 0.99) * 1.5, "a click at the seek")
        XCTAssertEqual(peakLevel(Array(b[Int(0.006 * sr)...])), 0, "the old place is gone after 5 ms")
    }

    func testDeletingTheSoundingNoteFadesItOut() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score([part([(0.2, 1.8, 220), (3.0, 3.5, 220)], total: 4)], total: 4))
        let a = playing(e, for: 1.0)
        e.load(score: score([part([(3.0, 3.5, 220)], total: 4)], total: 4))
        let b = e.renderOffline(duration: 0.3, restart: false)
        XCTAssertLessThanOrEqual(maxStep(a + b, 0.999, 1.006), maxStep(a, 0.8, 0.99) * 1.5, "a click where the note was deleted")
        XCTAssertGreaterThan(level(b, 0, 0.002), 0.2 * level(a, 0.9, 1.0), "a hard cut")
        XCTAssertEqual(peakLevel(Array(b[Int(0.006 * sr)...])), 0)
    }

    func testAnEditCrossfadesUnderASoundingNote() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score([part([(0.2, 3.8, 220)], total: 4)], total: 4))
        let a = playing(e, for: 1.0)
        e.load(score: score([part([(0.2, 3.8, 220)], total: 4, vowel: "ī")], total: 4))
        let b = e.renderOffline(duration: 0.5, restart: false)
        let x = a + b
        XCTAssertLessThanOrEqual(maxStep(x, 0.999, 1.006), maxStep(x, 0.8, 0.99) * 1.5, "a click at the edit")
        for t in stride(from: 0.99, to: 1.03, by: 0.002) {
            XCTAssertGreaterThan(level(x, t, t + 0.004), 0.4 * level(x, 0.9, 0.99), "a dip at \(t) s")
        }
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 1.2, minHz: 150), 220)), 15)
    }

    /// What a device does: the new Singers are built in the background and the restart comes when they are
    /// ready; then the writer needs a few milliseconds to render them. Here the new stream is withheld for
    /// 60 ms after the restart: the old one has to sing on through it.
    func testTheOldStreamSingsUntilTheNewOneArrives() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score([part([(0.2, 3.8, 220)], total: 4)], total: 4))
        var x = playing(e, for: 1.0)
        // a restart whose Singers are not there yet: nothing is pushed for it
        idtap_engine_vocal_restart(e.rawHandle, 9_000)
        var l = [Float](repeating: 0, count: 256), r = l
        func pull(_ seconds: Double, pump: Bool) {
            for _ in 0..<Int(seconds * sr / 256) {
                idtap_engine_process_commands(e.rawHandle)
                if pump { e.vocal.pump() }
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in e.renderRaw(lp.baseAddress!, rp.baseAddress!, 256) } }
                x += l
            }
        }
        pull(0.06, pump: false)
        e.vocal.install(serial: 9_001, parts: [0: part([(0.2, 3.8, 330)], total: 4)], voices: [:])
        idtap_engine_vocal_restart(e.rawHandle, 9_001)
        pull(0.4, pump: true)
        for t in stride(from: 0.98, to: 1.12, by: 0.004) {
            XCTAssertGreaterThan(level(x, t, t + 0.004), 0.4 * level(x, 0.9, 0.98), "a hole at \(t) s")
        }
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 1.03, minHz: 150), 220)), 15, "the old note, while waiting")
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 1.3, minHz: 150), 330)), 15, "the new note, once it is there")
        XCTAssertLessThanOrEqual(maxStep(x, 1.0, 1.2), maxStep(x, 0.8, 0.99) * 2, "a click in the handover")
    }

    /// An edit to one track builds that track's rows only, and a preset on one track likewise; the others
    /// are sung from the rows they had. The sound is the same either way.
    func testOnlyTheChangedTrackIsRebuilt() throws {
        let p0 = part([(0.2, 1.8, 220)], total: 2), p1 = part([(0.4, 1.6, 330)], total: 2)
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score([p0, p1], total: 2))
        XCTAssertEqual(e.vocal.lastBuilt, [0, 1])
        let first = e.renderOffline(duration: 2)
        e.load(score: score([p0, part([(0.4, 1.6, 392)], total: 2)], total: 2))
        XCTAssertEqual(e.vocal.lastBuilt, [1])
        e.setVoice(track: 0, VocalVoice(tractScale: 1.1))
        XCTAssertEqual(e.vocal.lastBuilt, [0])
        e.setVoice(track: 0, .neutral)
        e.load(score: score([p0, p1], total: 2))
        XCTAssertEqual(e.vocal.lastBuilt, [1], "track 0 is back to rows it had")
        XCTAssertEqual(e.renderOffline(duration: 2), first, "sung from kept rows, it is the same")
        let fresh = try AudioEngine(sampleRate: sr)
        fresh.load(score: score([p0, p1], total: 2))
        XCTAssertEqual(fresh.renderOffline(duration: 2), first)
    }

    /// With a device, every edit queues a build. A burst of them builds the newest only.
    func testABurstOfEditsBuildsTheNewestOnly() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score([part([(0.2, 1.8, 180)], total: 2)], total: 2))
        e.vocalBuildsInBackground = true
        var builds = 0
        let lock = NSLock()
        e.vocal.onInstall = { lock.lock(); builds += 1; lock.unlock() }
        let gate = DispatchSemaphore(value: 0)
        e.holdVocalBuilds(until: gate)                                  // the queue is busy while the edits come in
        for k in 0..<20 { e.load(score: score([part([(0.2, 1.8, 200 + Double(k))], total: 2)], total: 2)) }
        gate.signal()
        e.waitForVocalBuilds()
        XCTAssertEqual(builds, 1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))        // the restart is posted to the main thread
        let x = e.renderOffline(duration: 2)
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 1.0, minHz: 150), 219)), 15)
    }
}
