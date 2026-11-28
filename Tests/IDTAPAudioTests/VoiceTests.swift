// Sarangi, voice, chikari and metronome: the parts of the engine that are judged by not
// misbehaving rather than by a number — non-silent, finite, and inside the headroom — plus the
// metronome, whose whole job is to land on the beat.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class VoiceTests: XCTestCase {

    func testSarangiRendersCleanly() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .sarangi, hz: 220, duration: 2.0, points: 401))
        let out = e.renderOffline(duration: 2.0)
        XCTAssertTrue(allFinite(out), "sarangi produced a NaN or an infinity")
        XCTAssertGreaterThan(rms(out[48_000..<96_000]), 0.001, "sarangi is silent")
        XCTAssertLessThan(peakLevel(out), 1.0)
    }

    /// Synths.vue fades only the bow into silence; freq and gain hold, so the 0.98-feedback loop
    /// rings out. A zeroed gain cut the tail with a step at every note end.
    func testSarangiRingsOutIntoSilence() throws {
        let note = ScoreSegment(start: 0, duration: 0.5, logFreq: [Float](repeating: lg(220), count: 101),
                                articulations: [], vowel: nil, fromSilence: true, toSilence: true)
        let rest = ScoreSegment(start: 0.5, duration: 0.5, silent: true)
        let score = Score(duration: 1.0,
                          tracks: [ScoreTrack(instrument: .sarangi, instrumentationName: "Sarangi",
                                              strings: [ScoreString(segments: [note, rest])])])
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        let out = e.renderOffline(duration: 1.0)
        XCTAssertTrue(allFinite(out))
        let end = 24_000
        let sustain = rms(out[(end - 4_800)..<(end - 480)])          // last 90 ms of bowing
        let tail = rms(out[(end + 960)..<(end + 2_400)])             // 20-50 ms after the bow stops
        XCTAssertGreaterThan(tail, sustain * 0.2, "the string is cut off instead of ringing out (sustain \(sustain), tail \(tail))")
        // No step at the boundary: the largest sample-to-sample jump right after the end is no
        // bigger than what the bowed sustain itself contains.
        func maxJump(_ r: Range<Int>) -> Float { zip(out[r], out[(r.lowerBound + 1)...]).map { abs($0 - $1) }.max() ?? 0 }
        XCTAssertLessThanOrEqual(maxJump(end..<(end + 480)), maxJump((end - 4_800)..<(end - 480)) * 1.5)
        // And it is a decay, not a stuck note.
        XCTAssertLessThan(rms(out[(end + 19_200)..<(end + 24_000)]), tail)
    }

    func testVocalRendersCleanly() throws {
        for vowel in Int32(0)..<11 {
            let e = try AudioEngine(sampleRate: 48_000)
            e.load(score: steadyScore(instrument: .vocalMale, hz: 220, duration: 1.0,
                                      points: 201, vowel: vowel))
            let out = e.renderOffline(duration: 1.0)
            XCTAssertTrue(allFinite(out), "vowel \(vowel) produced a NaN or an infinity")
            XCTAssertGreaterThan(rms(out[24_000..<48_000]), 0.001, "vowel \(vowel) is silent")
            XCTAssertLessThan(peakLevel(out), 1.0, "vowel \(vowel) clipped")
        }
    }

    func testGlidingSarangiTracksItsPitch() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: glideScore(instrument: .sarangi, fromHz: 220, toHz: 440, duration: 1.5))
        let out = e.renderOffline(duration: 1.5)
        XCTAssertTrue(allFinite(out))
        let f = autocorrelationHz(out, sampleRate: 48_000, centerSeconds: 0.75)
        XCTAssertEqual(f, 311.127, accuracy: 311.127 * 0.02, "measured \(f) Hz")
    }

    func testChikariStrumSounds() throws {
        let chikari = ChikariPart(frequencies: [220, 330, 440, 660],
                                  strums: [ChikariStrum(time: 0.2, stringMask: 0b1111,
                                                        strumDelay: 0.01, amplitude: 0.5)])
        let seg = ScoreSegment(start: 0, duration: 1.0, silent: true)
        let score = Score(duration: 1.0,
                          tracks: [ScoreTrack(instrument: .sitar, instrumentationName: "Sitar",
                                              strings: [ScoreString(segments: [seg])],
                                              chikari: chikari)])
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        let out = e.renderOffline(duration: 1.0)
        XCTAssertTrue(allFinite(out))
        XCTAssertEqual(peakLevel(Array(out[0..<9_500])), 0, accuracy: 1e-9, "sounded before the strum")
        XCTAssertGreaterThan(rms(out[12_000..<36_000]), 0.001, "the strum is silent")
        XCTAssertLessThan(peakLevel(out), 1.0)
    }

    func testMetronomePulsesLandOnTheBeat() throws {
        let times = [0.1, 0.6, 1.1, 1.6, 2.1]
        let pulses = times.enumerated().map { MeterPulse(time: $1, isVibhag: $0 % 4 == 0) }
        let score = Score(duration: 2.5, tracks: [], meterPulses: pulses)
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        e.setMetronome(enabled: true)
        let out = e.renderOffline(duration: 2.5)
        XCTAssertTrue(allFinite(out))
        XCTAssertLessThan(peakLevel(out), 1.0, "the metronome clips at unity gain")
        let onsets = onsetTimes(out, sampleRate: 48_000, relative: 0.05, gapSeconds: 0.2)
        XCTAssertEqual(onsets.count, times.count, "found onsets at \(onsets)")
        for (measured, expected) in zip(onsets, times) {
            XCTAssertEqual(measured, expected, accuracy: 0.002, "click at \(measured), expected \(expected)")
        }
    }

    func testTuningDroneRingsAtItsDegree() throws {
        let score = Score(duration: 2.0, tracks: [], meterPulses: [],
                          tuningTones: [TuningTone(frequency: 261.6255653, label: "S")])
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        e.setTuningGain(degree: 0, gain: 1.0)
        let out = e.renderOffline(duration: 2.0)
        let f = spectralPeakHz(out, sampleRate: 48_000, from: 24_000, count: 32_768)
        XCTAssertEqual(cents(f, 261.6255653), 0, accuracy: 2, "measured \(f) Hz")
    }

    func testVowelIndexLookup() {
        XCTAssertEqual(AudioEngine.vowelIndex(for: "a"), 0)
        XCTAssertEqual(AudioEngine.vowelIndex(for: "ā"), 1)
        XCTAssertEqual(AudioEngine.vowelIndex(for: "au"), 9)
        XCTAssertEqual(AudioEngine.vowelIndex(for: "_"), 10)
        XCTAssertNil(AudioEngine.vowelIndex(for: "zz"))
    }
}

import IDTAPCore
import IDTAPDSP

final class VowelTableAgreementTests: XCTestCase {
    /// Core keeps its own copy of the vowel order (it cannot link the DSP); the two must agree.
    func testCoreVowelOrderMatchesTheEngine() {
        for (i, name) in ScoreBuilder.engineVowelNames.enumerated() {
            XCTAssertEqual(name.withCString { idtap_vowel_index($0) }, Int32(i), "vowel \(name)")
        }
    }
}

/// #25: a gain that jumps (a click on a slider track) glides instead, so it does not click.
final class GainGlideTests: XCTestCase {
    private func droneEngine() throws -> AudioEngine {
        let score = Score(duration: 4.0, tracks: [], meterPulses: [],
                          tuningTones: [TuningTone(frequency: 220, label: "S")])
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        return e
    }

    /// Peak of |x| over [from, from + count).
    private func peak(_ x: [Float], _ from: Int, _ count: Int) -> Float {
        x[from..<(from + count)].map { abs($0) }.max() ?? 0
    }

    func testTuningGainGlidesUp() throws {
        let e = try droneEngine()
        e.setTuningGain(degree: 0, gain: 1)
        let out = e.renderOffline(duration: 0.5)
        let full = peak(out, 24_000 - 480, 480)
        XCTAssertGreaterThan(full, 0.05)
        // 1 ms in: still near silence. 20 ms in (of a 50 ms ramp): on the way. 200 ms: there.
        XCTAssertLessThan(peak(out, 0, 48), full * 0.1)
        XCTAssertGreaterThan(peak(out, 960 - 240, 240), full * 0.3)
        XCTAssertLessThan(peak(out, 960 - 240, 240), full * 0.8)
        XCTAssertEqual(peak(out, 9600 - 480, 480), full, accuracy: full * 0.02)
    }

    func testMasterGainJumpGlides() throws {
        let e = try droneEngine()
        e.setTuningGain(degree: 0, gain: 1)
        _ = e.renderOffline(duration: 0.5)              // drone at full level, master 1
        e.setMasterGain(0.1)
        let out = e.renderOffline(duration: 0.3, restart: false)
        let before = peak(out, 0, 220)                  // one 220 Hz period: master barely moved
        XCTAssertGreaterThan(before, 0.05)
        XCTAssertEqual(peak(out, 14_400 - 480, 480) * 10, before, accuracy: before * 0.1,
                       "settles at a tenth of the level")
        // No step: the change between neighbouring samples never exceeds a pure 220 Hz sine's.
        let maxSlope = before * Float(2 * Double.pi * 220 / 48_000) * 1.05
        for i in 1..<out.count { XCTAssertLessThan(abs(out[i] - out[i - 1]), maxSlope, "step at \(i)") }
    }
}
