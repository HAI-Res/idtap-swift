// Keeping the recording reader and the streaming thread in step.
//
// The two sides share nothing but the ring and one atomic (`wanted_position`), so every place the
// reader's position jumps has to announce itself, or the streamer keeps decoding towards the end
// of the file while the reader waits for frames that will never come. These tests drive the same
// C ABI the real streamer uses, from a fake that is serviced between render blocks — which is
// exactly the interleaving of a decode thread next to an audio thread, minus the timing.
//
// The recording is a tone whose frequency changes every second (500, 1000, 2000, 3000, 4000 Hz,
// repeating), so the pitch of the output says where in the recording the engine is reading.

import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

/// Stands in for RecordingStreamer: a tone generator that pushes 1024-frame chunks carrying
/// their musical position, and re-seeks when the engine publishes a wanted position.
final class FakeStreamer {
    static let sampleRate = 48_000.0
    static let bandHz: [Double] = [500, 1000, 2000, 3000, 4000]

    private let handle: OpaquePointer
    let lengthFrames: Int64
    private let hz: (Int64) -> Double
    /// Position of the next frame to push, or nil until the engine has said where to start.
    private(set) var pushPosition: Int64?
    /// Every wanted position the engine has published, in order.
    private(set) var seeks: [Int64] = []
    private var chunk = [Float](repeating: 0, count: 2048)

    /// Calls `recording_set_length` like the real streamer, and like it pushes nothing until the
    /// engine has published a position. (A fake that started at 0 on its own masked the bugs
    /// these tests are for: the engine's first seek re-seeked it to 0, and the second copy of the
    /// opening trailed the stretched reader by just about its lookahead.)
    init(engine: AudioEngine, seconds: Double = 30, hz: ((Int64) -> Double)? = nil) {
        handle = engine.rawHandle
        lengthFrames = Int64(seconds * Self.sampleRate)
        self.hz = hz ?? { frame in
            Self.bandHz[Int(frame / Int64(Self.sampleRate)) % Self.bandHz.count]
        }
        idtap_engine_recording_set_length(handle, lengthFrames)
    }

    /// One turn of the streaming thread: honour a re-seek, then fill whatever the ring will take.
    func service() {
        let wanted = idtap_engine_recording_wanted_position(handle)
        if wanted >= 0 {
            seeks.append(wanted)
            pushPosition = wanted
        }
        guard var pos = pushPosition else { return }
        while pos < lengthFrames, idtap_engine_recording_writable(handle) >= 1024 {
            let n = Int(min(1024, lengthFrames - pos))
            for i in 0..<n {
                let frame = pos + Int64(i)
                let v = Float(0.5 * sin(2 * Double.pi * hz(frame) * Double(frame) / Self.sampleRate))
                chunk[2 * i] = v
                chunk[2 * i + 1] = v
            }
            let accepted = chunk.withUnsafeBufferPointer {
                idtap_engine_recording_push(handle, $0.baseAddress, Int32(n), pos)
            }
            if accepted <= 0 { break }
            pos += Int64(accepted)
        }
        pushPosition = pos
    }
}

final class RecordingSyncTests: XCTestCase {
    private let sr = 48_000.0

    private func makeEngine() throws -> AudioEngine {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: Score(duration: 30))
        e.setRecordingGain(1)
        e.setMasterGain(1)
        return e
    }

    /// Renders `seconds` of output in 256-frame blocks, servicing the streamer before each block
    /// as the I/O thread would run alongside the audio thread. Returns the mono mix.
    private func render(_ e: AudioEngine, _ s: FakeStreamer, seconds: Double) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(Int(seconds * sr))
        var l = [Float](repeating: 0, count: 256)
        var r = [Float](repeating: 0, count: 256)
        while out.count < Int(seconds * sr) {
            s.service()
            e.render(left: &l, right: &r, frames: 256)
            for i in 0..<256 { out.append(0.5 * (l[i] + r[i])) }
        }
        return out
    }

    private func peakHz(_ out: [Float], from: Double, seconds: Double) -> Double {
        spectralPeakHz(out, sampleRate: sr, from: Int(from * sr), count: Int(seconds * sr),
                       minHz: 200, maxHz: 8_000)
    }

    private func level(_ out: [Float], from: Double, to: Double) -> Double {
        rms(out[Int(from * sr)..<Int(to * sr)])
    }

    // MARK: Finding 1 — re-priming without a re-seek

    /// Speed 0.5 → 1 while playing. The stretched reader runs ahead of the transport; falling
    /// back to reading at the transport is a jump backwards and has to be announced.
    func testSpeedReturningToUnityKeepsTheRecordingPlaying() throws {
        let e = try makeEngine()
        let s = FakeStreamer(engine: e)
        e.speed = 0.5
        e.seek(to: 0)
        e.play()
        let stretched = render(e, s, seconds: 1.0)          // musical 0 → 0.5 s
        XCTAssertGreaterThan(level(stretched, from: 0.5, to: 1.0), 0.1, "nothing while stretched")

        e.speed = 1
        let unity = render(e, s, seconds: 1.0)              // musical 0.5 → 1.5 s
        XCTAssertGreaterThan(level(unity, from: 0.5, to: 1.0), 0.1,
                             "the recording went silent when the speed returned to 1")
        XCTAssertEqual(peakHz(unity, from: 0.55, seconds: 0.4), 1000, accuracy: 20,
                       "musical 1.05–1.45 s is the 1000 Hz band")
    }

    /// Transposition 700 → 0 cents at unity speed takes the same stretched → plain path.
    func testTranspositionReturningToZeroKeepsTheRecordingPlaying() throws {
        let e = try makeEngine()
        let s = FakeStreamer(engine: e)
        e.transpositionCents = 700
        e.seek(to: 0)
        e.play()
        _ = render(e, s, seconds: 0.5)
        e.transpositionCents = 0
        let plain = render(e, s, seconds: 1.0)              // musical 0.5 → 1.5 s
        XCTAssertGreaterThan(level(plain, from: 0.5, to: 1.0), 0.1,
                             "the recording went silent when the transposition returned to 0")
        XCTAssertEqual(peakHz(plain, from: 0.55, seconds: 0.4), 1000, accuracy: 20)
    }

    /// `load(score:)` while stretched must not restart the stretcher: the transport has not moved.
    func testScoreSwapWhileStretchedKeepsTheRecordingPlaying() throws {
        let e = try makeEngine()
        let s = FakeStreamer(engine: e)
        e.speed = 0.5
        e.seek(to: 0)
        e.play()
        _ = render(e, s, seconds: 1.0)                      // musical 0 → 0.5 s
        e.load(score: Score(duration: 30))
        let after = render(e, s, seconds: 1.0)              // musical 0.5 → 1.0 s
        XCTAssertGreaterThan(level(after, from: 0.5, to: 1.0), 0.1,
                             "the recording went silent after a score swap at half speed")
        XCTAssertEqual(peakHz(after, from: 0.5, seconds: 0.4), 500, accuracy: 20)
    }

    /// Enabling a loop that ends behind the playhead jumps to the loop start. That is a seek in
    /// all but name and must re-seek the streamer like one.
    func testEnablingALoopBehindThePlayheadResumesTheRecording() throws {
        let e = try makeEngine()
        let s = FakeStreamer(engine: e)
        e.seek(to: 2.0)
        e.play()
        let before = render(e, s, seconds: 0.3)             // musical 2.0 → 2.3 s
        XCTAssertEqual(peakHz(before, from: 0.05, seconds: 0.2), 2000, accuracy: 30)

        e.setLoop(enabled: true, start: 0.5, end: 1.0)
        let after = render(e, s, seconds: 0.6)              // musical 0.5 → 1.0, wrap, 0.5 → 0.6
        XCTAssertGreaterThan(level(after, from: 0.2, to: 0.6), 0.1,
                             "the recording went silent after jumping back into the loop")
        XCTAssertEqual(peakHz(after, from: 0.2, seconds: 0.25), 500, accuracy: 20,
                       "the loop region is the 500 Hz band")
        XCTAssertEqual(s.seeks.last, 24_000, "the streamer was not told to re-seek to the loop start")
    }

    // MARK: Finding 2 — the hole after a jump at speed ≠ 1

    /// A seek empties the ring, and the stretcher re-primes in the same render. It must wait for
    /// the streamer rather than prime on silence and then discard the frames as they arrive.
    func testSeekWhileStretchedResumesWithoutAHole() throws {
        let e = try makeEngine()
        let s = FakeStreamer(engine: e)
        e.speed = 0.5
        e.seek(to: 0)
        e.play()
        _ = render(e, s, seconds: 0.5)
        e.seek(to: 2.0)
        let after = render(e, s, seconds: 1.0)              // musical 2.0 → 2.5 s
        let onset = firstOnsetSeconds(after, sampleRate: sr, relative: 0.1) ?? .infinity
        XCTAssertLessThan(onset, 0.02, "the recording resumed \(onset) s after the seek")
        XCTAssertGreaterThan(level(after, from: 0.02, to: 0.1), 0.1,
                             "the first 100 ms after the seek are a hole")
        XCTAssertEqual(peakHz(after, from: 0.2, seconds: 0.5), 2000, accuracy: 30)
    }

    /// The same at a loop wrap, which is a jump on every pass.
    func testLoopWrapWhileStretchedResumesWithoutAHole() throws {
        let e = try makeEngine()
        let s = FakeStreamer(engine: e)
        e.speed = 0.5
        e.setLoop(enabled: true, start: 0.5, end: 1.0)
        e.seek(to: 0.5)
        e.play()
        // One pass of the 0.5 s loop is 1.0 s of output at half speed; the wrap lands at 48 000.
        let out = render(e, s, seconds: 1.3)
        let after = Array(out[48_000...])
        let onset = firstOnsetSeconds(after, sampleRate: sr, relative: 0.1) ?? .infinity
        XCTAssertLessThan(onset, 0.02, "the recording resumed \(onset) s after the wrap")
        XCTAssertGreaterThan(level(after, from: 0.02, to: 0.1), 0.1,
                             "the first 100 ms after the wrap are a hole")
    }

    // MARK: Finding 3 — starting a new recording

    /// A freshly loaded recording is asked for from the transport position, not from zero.
    func testANewRecordingIsRequestedFromTheTransport() throws {
        let e = try makeEngine()
        e.seek(to: 2.2)
        var l = [Float](repeating: 0, count: 256)
        var r = [Float](repeating: 0, count: 256)
        e.render(left: &l, right: &r, frames: 256)          // the seek lands; still paused
        XCTAssertEqual(idtap_engine_recording_wanted_position(e.rawHandle), 105_600,
                       "the seek's own request, consumed here so what follows is the load's")
        let s = FakeStreamer(engine: e)
        e.render(left: &l, right: &r, frames: 256)
        s.service()
        XCTAssertEqual(s.seeks, [105_600], "the streamer was not pointed at the transport")
        XCTAssertEqual(s.pushPosition ?? -1, 105_600 + 63 * 1024, "the ring was not filled from there")
    }

    /// Switching recordings must not play what the previous one had buffered.
    func testSwitchingRecordingsDoesNotPlayTheOldOne() throws {
        let e = try makeEngine()
        let old = FakeStreamer(engine: e, hz: { _ in 500 })
        e.seek(to: 0)
        e.play()
        let first = render(e, old, seconds: 0.5)
        XCTAssertEqual(peakHz(first, from: 0.1, seconds: 0.3), 500, accuracy: 10)

        idtap_engine_recording_clear(e.rawHandle)           // what RecordingStreamer.stop does
        let new = FakeStreamer(engine: e, hz: { _ in 1000 })
        let second = render(e, new, seconds: 0.5)
        XCTAssertEqual(peakHz(second, from: 0.1, seconds: 0.3), 1000, accuracy: 10,
                       "the old recording is still coming out of the ring")
    }

    // MARK: Finding 4

    func testANegativeLoopStartIsClampedToZero() throws {
        let e = try makeEngine()
        let s = FakeStreamer(engine: e)
        e.setLoop(enabled: true, start: -0.5, end: 0.5)
        e.seek(to: 0)
        e.play()
        var l = [Float](repeating: 0, count: 256)
        var r = [Float](repeating: 0, count: 256)
        var lowest = 0.0
        for _ in 0..<(48_000 / 256) {
            s.service()
            e.render(left: &l, right: &r, frames: 256)
            lowest = min(lowest, e.musicalTime)
        }
        XCTAssertGreaterThanOrEqual(lowest, 0, "musical time went to \(lowest)")
        XCTAssertFalse(s.seeks.contains { $0 < 0 }, "a negative position was published: \(s.seeks)")
    }
}
