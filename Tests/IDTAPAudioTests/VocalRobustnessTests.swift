// The vocal voice at its edges: damaged input, a handover the writer is late for, a new piece loaded while
// the old one sings, teardown with the pump thread running, loop passes at speeds where the pass length is
// not a whole number of frames, and offline blocks larger than what the ring holds ahead.

import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

final class VocalRobustnessTests: XCTestCase {
    private let sr = 48_000.0

    private func part(_ notes: [(Double, Double, Double)], total: Double) -> VocalPart {
        let n = VocalPart.frameCount(duration: total)
        var f0 = [Double](repeating: 0, count: n), gain = f0
        var spans: [VocalSpan] = []
        for (start, end, hz) in notes {
            for k in VocalPart.frames(start: start, end: end, count: n)! { f0[k] = hz; gain[k] = 1 }
            spans.append(VocalSpan(start: start, end: end, vowel: "a"))
        }
        return VocalPart(f0: f0, gain: gain, spans: spans, female: false)
    }

    private func score(_ p: VocalPart, total: Double, instrument: ScoreInstrument = .vocalMale) -> Score {
        var s = steadyScore(instrument: instrument, hz: 220, duration: total, points: 2, vowel: 0)
        s.tracks[0].vocal = p
        return s
    }

    private func level(_ x: [Float], _ t0: Double, _ t1: Double) -> Double {
        rms(x[Int(t0 * sr)..<min(x.count, Int(t1 * sr))])
    }

    /// The longest run of exactly zero samples in `x[from...]`.
    private func longestSilence(_ x: [Float], from: Int) -> (length: Int, at: Int) {
        var best = 0, bestAt = 0, run = 0
        for i in from..<x.count {
            if x[i] == 0 { run += 1; if run > best { best = run; bestAt = i - run + 1 } } else { run = 0 }
        }
        return (best, bestAt)
    }

    // MARK: Damaged input

    /// JSON has no NaN: one bad control point must not take the whole track with it.
    func testANaNControlPointSilencesItsNoteOnly() throws {
        let good = ScoreSegment(start: 0.2, duration: 0.6, logFreq: [lg(220), lg(220)], vowel: 0, fromSilence: true, toSilence: true)
        let bad = ScoreSegment(start: 1.0, duration: 0.6, logFreq: [lg(220), .nan], vowel: 0, fromSilence: true, toSilence: true)
        let s = Score(duration: 2, tracks: [ScoreTrack(instrument: .vocalMale, instrumentationName: "v",
                                                       strings: [ScoreString(segments: [good, bad])])])
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: s)
        let x = e.renderOffline(duration: 1.8)
        XCTAssertTrue(allFinite(x))
        XCTAssertGreaterThan(level(x, 0.35, 0.75), 0.01, "the first note is not sung")
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 0.55, minHz: 150), 220)), 15)
    }

    func testNonFiniteFramesTimesAndANegativeSeedStillSing() throws {
        var p = part([(0.2, 0.8, 220), (1.0, 1.6, 220)], total: 2)
        p.f0[130] = .nan; p.f0[131] = .infinity; p.gain[132] = -.infinity
        p.spans.append(VocalSpan(start: .nan, end: 1.9, vowel: "a"))
        p.spans.append(VocalSpan(start: 1.7, end: .infinity, vowel: "a"))
        p.spans[0].syllable = VocalSyllable(start: .nan, duration: 0.6, pack: "hindustani")
        p.seed = -3
        XCTAssertFalse(VocalStreamer.renderClip(p, voice: nil, sampleRate: sr).isEmpty, VocalStreamer.lastError())
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score(p, total: 2))
        let x = e.renderOffline(duration: 1.8)
        XCTAssertTrue(allFinite(x))
        XCTAssertGreaterThan(level(x, 0.35, 0.75), 0.01)
        XCTAssertGreaterThan(level(x, 1.05, 1.25), 0.01, "the note with bad frames in it is sung up to them")
    }

    // MARK: Handover

    /// New material whose writer is one chunk in when the engine looks: the engine must not move to a stream
    /// that ends 10 ms on while the old one is still there.
    func testTheOldStreamIsNotLeftForOneChunkOfTheNew() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score(part([(0.2, 3.8, 220)], total: 4), total: 4))
        e.seek(to: 0); e.play()
        var x = e.renderOffline(duration: 1.0, restart: false)
        idtap_engine_vocal_restart(e.rawHandle, 9_000)
        idtap_engine_process_commands(e.rawHandle)
        var st = idtap_vocal_state()
        idtap_engine_vocal_state(e.rawHandle, &st)
        XCTAssertEqual(st.serial, 9_000)
        let chunk = (0..<512).map { Float(0.5 * sin(2 * Double.pi * 330 * Double($0) / sr)) }
        XCTAssertEqual(idtap_engine_vocal_push(e.rawHandle, 0, chunk, 512, st.generation, 0, 0), 512)
        var l = [Float](repeating: 0, count: 256), r = l
        for _ in 0..<8 {                                               // 2048 frames, nothing more pushed
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in e.renderRaw(lp.baseAddress!, rp.baseAddress!, 256) } }
            x += l
        }
        let before = level(x, 0.9, 1.0)
        for t in stride(from: 1.0, to: 1.0 + 2048 / sr - 0.004, by: 0.004) {
            XCTAssertGreaterThan(level(x, t, t + 0.004), 0.4 * before, "the voice dropped out at \(t) s")
        }
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 1.02, windowSeconds: 0.03, minHz: 150), 220)), 15,
                          "the old stream, while the new one is not far enough ahead")
    }

    /// The handover still happens once the new stream is far enough ahead, and without a hole.
    func testTheHandoverComesOnceTheNewStreamIsAhead() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score(part([(0.2, 3.8, 220)], total: 4), total: 4))
        e.seek(to: 0); e.play()
        var x = e.renderOffline(duration: 1.0, restart: false)
        e.load(score: score(part([(0.2, 3.8, 330)], total: 4), total: 4))
        x += e.renderOffline(duration: 0.5, restart: false)
        for t in stride(from: 0.99, to: 1.2, by: 0.004) {
            XCTAssertGreaterThan(level(x, t, t + 0.004), 0.4 * level(x, 0.9, 0.99), "a hole at \(t) s")
        }
        XCTAssertLessThan(abs(cents(autocorrelationHz(x, sampleRate: sr, centerSeconds: 1.1, minHz: 150), 330)), 15)
    }

    // MARK: A new piece

    /// A score with a different track layout is another piece: its Singers are built in the background, and
    /// until they are there the old piece's voice must be silent, not sing on over the new score.
    func testANewPieceSilencesTheOldVoiceAtOnce() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score(part([(0.2, 3.8, 220)], total: 4), total: 4))
        e.seek(to: 0); e.play()
        let a = e.renderOffline(duration: 1.0, restart: false)
        e.vocalBuildsInBackground = true
        let gate = DispatchSemaphore(value: 0)
        e.holdVocalBuilds(until: gate)
        e.load(score: score(part([], total: 4), total: 4, instrument: .vocalFemale))
        let b = e.renderOffline(duration: 0.3, restart: false)
        gate.signal()
        e.waitForVocalBuilds()
        XCTAssertGreaterThan(level(a, 0.9, 1.0), 0.01)
        XCTAssertGreaterThan(level(b, 0, 0.002), 0.2 * level(a, 0.9, 1.0), "cut, not faded")
        XCTAssertEqual(peakLevel(Array(b[Int(0.006 * sr)...])), 0, "the old piece sang on over the new one")
    }

    // MARK: Teardown

    /// Engines made, played with the pump thread running, and destroyed: `stop` returns only when the thread
    /// is out of the engine, so destroying it straight after is safe.
    func testDestroyingAnEngineWhileItsPumpThreadRuns() throws {
        let s = score(part([(0.0, 1.0, 220)], total: 1), total: 1)
        var l = [Float](repeating: 0, count: 512), r = l
        for i in 0..<150 {
            let e = try AudioEngine(sampleRate: sr)
            e.load(score: s)
            e.vocal.start()
            e.play()
            if i % 3 == 0 { usleep(UInt32(i % 7) * 700) }
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in e.renderRaw(lp.baseAddress!, rp.baseAddress!, 512) } }
            if i % 2 == 0 { e.vocal.stop(); e.vocal.stop() }           // twice is harmless
        }
    }

    /// `stop` returns when the pump thread has exited.
    func testStopWaitsForThePumpThread() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score(part([(0.0, 1.0, 220)], total: 1), total: 1))
        for _ in 0..<50 {
            e.vocal.start()
            usleep(500)
            XCTAssertEqual(e.vocal.threadExited.wait(timeout: .now()), .timedOut, "the pump thread is not running")
            e.vocal.stop()
            XCTAssertEqual(e.vocal.threadExited.wait(timeout: .now()), .success, "stop returned with the pump thread still running")
        }
    }

    /// A streamer whose last reference is the pump thread's own stops itself there without waiting for itself.
    func testAStreamerReleasedOnItsOwnThread() throws {
        let handle = try XCTUnwrap(idtap_engine_create(sr, 1024))
        defer { idtap_engine_destroy(handle) }
        for i in 0..<200 {
            var v: VocalStreamer? = VocalStreamer(handle: handle, sampleRate: sr)
            weak var w = v
            v!.start()
            let exited = v!.threadExited
            usleep(UInt32(i % 5) * 100)
            v = nil
            XCTAssertEqual(exited.wait(timeout: .now() + 5), .success, "the pump thread did not exit")
            XCTAssertNil(w)
        }
    }

    // MARK: Loop passes

    /// At a speed where a loop pass is not a whole number of output frames, passes differ by a frame, and the
    /// writer and the engine can disagree about which pass gets it. No pass may end in a silent sub-block.
    func testNoSilentSubBlockAtALoopWrap() throws {
        for speed in [0.6, 0.7, 0.9, 1.1, 1.3, 1.7] {
            let e = try AudioEngine(sampleRate: sr)
            e.load(score: score(part([(1.8, 2.9, 220)], total: 4), total: 4))
            e.speed = speed
            e.setLoop(enabled: true, start: 2.0, end: 2.7)
            e.seek(to: 2.0); e.play()
            let x = e.renderOffline(duration: 6.3 * 0.7 / speed, restart: false)
            let gap = longestSilence(x, from: Int(0.05 * sr))
            XCTAssertLessThan(gap.length, 8, "speed \(speed): \(gap.length) silent frames at \(gap.at) (a pass is \(0.7 * sr / speed) frames)")
        }
    }

    // MARK: Large offline blocks

    func testALargeOfflineBlockKeepsTheVoice() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score(part([(0.2, 1.4, 220)], total: 2), total: 2))
        let big = e.renderOffline(duration: 1.5, blockFrames: 16_384)
        let small = e.renderOffline(duration: 1.5, blockFrames: 512)
        for t in stride(from: 0.3, to: 1.3, by: 0.1) {
            XCTAssertGreaterThan(level(big, t, t + 0.1), 0.01, "no voice at \(t) s")
            XCTAssertEqual(level(big, t, t + 0.1), level(small, t, t + 0.1), accuracy: 0.02 * level(small, t, t + 0.1))
        }
    }
}
