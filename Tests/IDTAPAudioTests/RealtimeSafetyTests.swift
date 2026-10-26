// The render callback must not allocate. Not "should not" — a malloc on the audio thread can
// take a lock held by another thread and drop a buffer, and the failure is intermittent enough
// that nobody ever tracks it down. So it is asserted, with libmalloc's own hook counting every
// allocation the rendering thread makes.

import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

final class RealtimeSafetyTests: XCTestCase {

    /// Everything the engine can be asked to do at once: two sitar strings with plucks and a
    /// dampen, a chikari strumming, a bowed string, a voice, the metronome and two drones.
    private func busyScore() -> Score {
        func arts(_ base: Double) -> [ScoreArticulation] {
            stride(from: base, to: 10.0, by: 0.37).map {
                ScoreArticulation(time: $0, kind: $0 > 5 ? .dampen : .pluck, amplitude: 0.5)
            }
        }
        let glide = (0...2001).map { Float(log2(220.0) + 0.5 * sin(Double($0) * 0.01)) }
        func string(_ base: Double) -> ScoreString {
            ScoreString(segments: [ScoreSegment(start: 0, duration: 10, logFreq: glide,
                                                gain: [Float](repeating: 0.8, count: 2002),
                                                articulations: arts(base),
                                                fromSilence: true, toSilence: true)])
        }
        let chikari = ChikariPart(frequencies: [220, 330, 440, 660],
                                  strums: stride(from: 0.1, to: 10.0, by: 0.9).map {
                                      ChikariStrum(time: $0, stringMask: 0b1111,
                                                   strumDelay: 0.01, amplitude: 0.5)
                                  })
        return Score(
            duration: 10,
            tracks: [
                ScoreTrack(instrument: .sitar, instrumentationName: "Sitar",
                           strings: [string(0.2), string(0.35)], chikari: chikari),
                ScoreTrack(instrument: .sarangi, instrumentationName: "Sarangi",
                           strings: [string(0.25)]),
                ScoreTrack(instrument: .vocalMale, instrumentationName: "Vocal (M)",
                           strings: [ScoreString(segments: [
                               ScoreSegment(start: 0, duration: 10, logFreq: glide,
                                            vowel: 3, fromSilence: true, toSilence: true)])]),
            ],
            meterPulses: stride(from: 0.0, to: 10.0, by: 0.5).enumerated().map {
                MeterPulse(time: $1, isVibhag: $0 % 4 == 0)
            },
            tuningTones: [TuningTone(frequency: 220, label: "S"),
                          TuningTone(frequency: 330, label: "P")])
    }

    func testRenderDoesNotAllocate() throws {
        let e = try AudioEngine(sampleRate: 48_000, maxBlockFrames: 512)
        e.load(score: busyScore())
        e.setMetronome(enabled: true)
        e.setTuningGain(degree: 0, gain: 0.5)
        e.setTuningGain(degree: 1, gain: 0.5)
        e.audition(instrument: .sitar, frequency: 440, duration: 8)
        e.seek(to: 0)
        e.play()

        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)

        // The first block swaps in the score and reprimes every voice; that is control-thread
        // work handed over at a block boundary, so it is not what is being measured.
        e.render(left: &l, right: &r, frames: 512)

        let blocks = Int32(10.0 * 48_000 / 512)
        var allocations: Int64 = 0
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                allocations = idtap_debug_render_blocks(e.rawHandle, lp.baseAddress!,
                                                        rp.baseAddress!, 512, blocks)
            }
        }

        XCTAssertEqual(allocations, 0, "render allocated \(allocations) times over 10 s")
        e.pause()
        XCTAssertTrue(allFinite(l))
    }

    /// The measurement is only worth anything if the hook actually sees allocations, so prove
    /// it does before trusting a zero.
    func testTheAllocationHookSeesAnAllocation() {
        idtap_debug_alloc_watch_begin()
        var scratch: [Float] = []
        for i in 0..<200 { scratch.append(Float(i)) }
        let counted = idtap_debug_alloc_watch_end()
        XCTAssertGreaterThan(counted, 0, "the malloc hook is not installed; the zero above is empty")
        XCTAssertEqual(scratch.count, 200)
    }

    /// An edit while playing: the audio thread swaps programs and carries every voice across
    /// (delay lines, the chikari's strings re-sorted). None of that may allocate.
    func testScoreSwapWhilePlayingDoesNotAllocate() throws {
        let e = try AudioEngine(sampleRate: 48_000, maxBlockFrames: 512)
        e.load(score: busyScore())
        e.seek(to: 0)
        e.play()
        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)
        for _ in 0..<20 { e.render(left: &l, right: &r, frames: 512) }
        var allocations: Int64 = 0
        for _ in 0..<5 {
            e.load(score: busyScore())     // control-thread work, outside the measurement
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    allocations += idtap_debug_render_blocks(e.rawHandle, lp.baseAddress!,
                                                             rp.baseAddress!, 512, 40)
                }
            }
        }
        XCTAssertEqual(allocations, 0, "a score swap during playback allocated \(allocations) times")
        e.pause()
    }

    func testEngineSurvivesAScoreSwapWhilePlaying() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: busyScore())
        e.play()
        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)
        for i in 0..<200 {
            if i % 37 == 0 { e.load(score: busyScore()) }
            e.render(left: &l, right: &r, frames: 512)
            XCTAssertTrue(allFinite(l))
        }
        e.pause()
    }
}
