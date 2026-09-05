// How much CPU each voice costs, per 256-frame block.
//
// No assertion: the numbers depend on the machine, the build configuration and what else is
// running, and a threshold would either be so loose it never fires or so tight it fires for
// nothing. What this is for is the record — the figures land in Sources/IDTAPAudio/HANDOFF.md,
// and anyone who makes the engine three times slower can run this and see it.
//
// A 256-frame block at 48 kHz is 5333 µs of audio, so the real-time factor printed alongside is
// the share of one core a voice needs to keep up.

import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

final class PerformanceTests: XCTestCase {

    private static let frames = 256
    private static let blockMicroseconds = Double(frames) / 48_000.0 * 1e6

    /// Best of five batches. The minimum is the right estimator here: interference from the rest
    /// of the machine only ever adds time, so the fastest batch is the one least polluted by it.
    ///
    /// `beforeBatch` is for the recording configurations, which have to be rewound and the ring
    /// refilled between batches — a starved ring measures the cost of producing silence.
    private func microsecondsPerBlock(_ e: AudioEngine, blocks: Int = 400,
                                      beforeBatch: ((AudioEngine) -> Void)? = nil) -> Double {
        var l = [Float](repeating: 0, count: Self.frames)
        var r = [Float](repeating: 0, count: Self.frames)
        var best = Double.infinity
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                beforeBatch?(e)
                for _ in 0..<50 { e.renderRaw(lp.baseAddress!, rp.baseAddress!, Self.frames) }
                for _ in 0..<5 {
                    beforeBatch?(e)
                    let start = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<blocks { e.renderRaw(lp.baseAddress!, rp.baseAddress!, Self.frames) }
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    best = min(best, Double(elapsed) / 1000.0 / Double(blocks))
                }
            }
        }
        return best
    }

    private func report(_ name: String, _ micros: Double) {
        let percent = micros / Self.blockMicroseconds * 100
        let padded = name.padding(toLength: 38, withPad: " ", startingAt: 0)
        print(String(format: "PERF  %@ %7.2f µs/block   %5.2f %% of one core", padded, micros, percent))
    }

    /// A long sustained segment on one string, with plucks and gain automation, so nothing is
    /// idling and the measurement is of a voice actually doing its job.
    private func busyString(instrument: ScoreInstrument, plucks: Bool) -> ScoreString {
        let points = (0...4001).map { Float(log2(220.0) + 0.4 * sin(Double($0) * 0.004)) }
        let arts = plucks
            ? stride(from: 0.2, to: 20.0, by: 0.31).map {
                ScoreArticulation(time: $0, kind: .pluck, amplitude: 0.5)
              }
            : []
        return ScoreString(segments: [
            ScoreSegment(start: 0, duration: 20, logFreq: points,
                         gain: [Float](repeating: 0.8, count: 4002),
                         articulations: arts, vowel: 3,
                         fromSilence: true, toSilence: true)
        ])
        _ = instrument
    }

    private func track(_ instrument: ScoreInstrument, strings: Int = 1,
                       chikari: Bool = false) -> ScoreTrack {
        let plucks = instrument == .sitar
        return ScoreTrack(
            instrument: instrument,
            instrumentationName: "\(instrument)",
            strings: (0..<strings).map { _ in busyString(instrument: instrument, plucks: plucks) },
            chikari: chikari
                ? ChikariPart(frequencies: [220, 330, 440, 660],
                              strums: stride(from: 0.1, to: 20.0, by: 0.7).map {
                                  ChikariStrum(time: $0, stringMask: 0b1111,
                                               strumDelay: 0.01, amplitude: 0.5)
                              })
                : nil)
    }

    private func engine(_ configure: (AudioEngine) -> Void) throws -> AudioEngine {
        let e = try AudioEngine(sampleRate: 48_000, maxBlockFrames: Int32(Self.frames))
        configure(e)
        e.seek(to: 0)
        e.play()
        return e
    }

    /// Fills the ring with a tone. 64 chunks is 1.37 s — more than the benchmark consumes, so
    /// nothing starves and the measurement is of the read path rather than of an empty ring.
    private func primeRecording(_ e: AudioEngine) {
        idtap_engine_recording_set_length(e.rawHandle, 48_000 * 10)
        var chunk = [Float](repeating: 0, count: 1024 * 2)
        var pushed: Int64 = 0
        for _ in 0..<62 {
            for i in 0..<1024 {
                let s = Float(0.5 * sin(2.0 * Double.pi * 440.0 * Double(pushed + Int64(i)) / 48_000))
                chunk[i * 2] = s
                chunk[i * 2 + 1] = s
            }
            let accepted = chunk.withUnsafeBufferPointer {
                idtap_engine_recording_push(e.rawHandle, $0.baseAddress, 1024, pushed)
            }
            if accepted == 0 { break }
            pushed += Int64(accepted)
        }
    }

    /// Rewind, let the seek land, then refill the ring — 62 chunks is 1.32 s, comfortably more
    /// than a 200-block batch consumes even at unity speed.
    private func rewindAndPrime(_ e: AudioEngine) {
        e.seek(to: 0)
        var l = [Float](repeating: 0, count: Self.frames)
        var r = [Float](repeating: 0, count: Self.frames)
        e.render(left: &l, right: &r, frames: Self.frames)
        e.seek(to: 0)
        primeRecording(e)
    }

    func testCostPerVoice() throws {
        print("PERF  --- 256-frame blocks at 48 kHz (5333 µs of audio each) ---")

        report("empty engine (transport only)", microsecondsPerBlock(try engine { _ in }))

        report("sitar, 1 string", microsecondsPerBlock(try engine {
            $0.load(score: Score(duration: 20, tracks: [track(.sitar)]))
        }))
        report("sitar, 2 strings + chikari", microsecondsPerBlock(try engine {
            $0.load(score: Score(duration: 20, tracks: [track(.sitar, strings: 2, chikari: true)]))
        }))
        report("sarangi, 1 string", microsecondsPerBlock(try engine {
            $0.load(score: Score(duration: 20, tracks: [track(.sarangi)]))
        }))
        report("vocal (Klatt), 1 string", microsecondsPerBlock(try engine {
            $0.load(score: Score(duration: 20, tracks: [track(.vocalMale)]))
        }))
        report("metronome, 4 pulses a second", microsecondsPerBlock(try engine {
            $0.load(score: Score(duration: 20, meterPulses: stride(from: 0.0, to: 20.0, by: 0.25)
                .enumerated().map { MeterPulse(time: $1, isVibhag: $0 % 4 == 0) }))
            $0.setMetronome(enabled: true)
        }))
        report("7 tuning drones", microsecondsPerBlock(try engine { e in
            e.load(score: Score(duration: 20, tuningTones: (0..<7).map {
                TuningTone(frequency: 220 * pow(2, Double($0) / 12), label: "\($0)")
            }))
            for d in 0..<7 { e.setTuningGain(degree: d, gain: 0.3) }
        }))
        report("recording, unity speed (bypassed)",
               microsecondsPerBlock(try engine { _ in }, blocks: 200, beforeBatch: rewindAndPrime))
        report("recording, 0.75 speed (stretched)",
               microsecondsPerBlock(try engine { $0.speed = 0.75 }, blocks: 200,
                                    beforeBatch: rewindAndPrime))

        let fourTracks = Score(
            duration: 20,
            tracks: [track(.sitar, strings: 2, chikari: true),
                     track(.sitar, strings: 2, chikari: true),
                     track(.sarangi, strings: 2),
                     track(.vocalMale)],
            meterPulses: stride(from: 0.0, to: 20.0, by: 0.25).enumerated().map {
                MeterPulse(time: $1, isVibhag: $0 % 4 == 0)
            },
            tuningTones: (0..<7).map { TuningTone(frequency: 220 * pow(2, Double($0) / 12), label: "\($0)") })
        report("4-track score + metronome + drones", microsecondsPerBlock(try engine { e in
            e.load(score: fourTracks)
            e.setMetronome(enabled: true)
            for d in 0..<7 { e.setTuningGain(degree: d, gain: 0.3) }
        }))
        report("the same, with the recording at 0.75", microsecondsPerBlock(try engine { e in
            e.load(score: fourTracks)
            e.setMetronome(enabled: true)
            for d in 0..<7 { e.setTuningGain(degree: d, gain: 0.3) }
            e.speed = 0.75
        }, blocks: 200, beforeBatch: rewindAndPrime))
    }
}
