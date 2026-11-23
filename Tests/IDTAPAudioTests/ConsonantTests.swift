// Consonant gestures on the Klatt voice (ScoreSegment.onset / .coda / .formants).

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class ConsonantTests: XCTestCase {

    private func syllable(onset: ScoreConsonant? = nil, coda: ScoreConsonant? = nil, formants: [Float]? = nil,
                          duration: Double = 0.6) throws -> [Float] {
        var score = glideScore(instrument: .vocalFemale, fromHz: 220, toHz: 220, duration: duration, vowel: 0)
        score.tracks[0].strings[0].segments[0].onset = onset
        score.tracks[0].strings[0].segments[0].coda = coda
        score.tracks[0].strings[0].segments[0].formants = formants
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        let out = e.renderOffline(duration: duration)
        XCTAssertTrue(allFinite(out))
        return out
    }

    /// RMS (dB) of [t0, t1) seconds, after a first difference when `high` (weights the hiss over the voice).
    private func level(_ x: [Float], _ t0: Double, _ t1: Double, high: Bool = false) -> Double {
        let a = Int(t0 * 48_000), b = min(x.count, Int(t1 * 48_000))
        var sum = 0.0
        for i in max(a, 1)..<b {
            let v = high ? Double(x[i] - x[i - 1]) : Double(x[i])
            sum += v * v
        }
        return 10 * log10(sum / Double(max(1, b - a)) + 1e-30)
    }

    private let s = ScoreConsonant(kind: .fricative, voiced: false, locus: [300, 1700, 2700], noiseHz: 6500, noiseBw: 2500,
                                   noiseGain: 1, hold: 0.1)
    private let p = ScoreConsonant(kind: .stop, voiced: false, locus: [250, 950, 2300], noiseHz: 1500, noiseBw: 3000,
                                   noiseGain: 0.5, hold: 0.055, vot: 0.06)
    private let m = ScoreConsonant(kind: .nasal, voiced: true, locus: [250, 950, 2300], hold: 0.07, transition: 0.04)

    func testAVoicelessStopIsSilentThenBurstsThenSings() throws {
        let x = try syllable(onset: p)
        let vowel = level(x, 0.3, 0.5)
        print("p: closure \(level(x, 0.01, 0.05) - vowel) dB, burst \(level(x, 0.056, 0.064) - vowel) dB, aspiration \(level(x, 0.07, 0.11) - vowel) dB re vowel")
        XCTAssertLessThan(level(x, 0.01, 0.05), vowel - 25)
        XCTAssertGreaterThan(level(x, 0.056, 0.064), vowel - 30)
        XCTAssertLessThan(level(x, 0.07, 0.11), vowel - 6)          // aspiration: quieter than the vowel
        XCTAssertGreaterThan(level(x, 0.07, 0.11), vowel - 35)      // but there
    }

    func testAFricativeHissesBeforeTheVowel() throws {
        let x = try syllable(onset: s), plain = try syllable()
        let vowel = level(x, 0.3, 0.5)
        print("s: hiss \(level(x, 0.02, 0.09) - vowel) dB re vowel; high band \(level(x, 0.02, 0.09, high: true) - level(plain, 0.3, 0.5, high: true)) dB re the vowel's")
        XCTAssertGreaterThan(level(x, 0.02, 0.09, high: true), level(plain, 0.3, 0.5, high: true) + 3)
        XCTAssertLessThan(level(x, 0.02, 0.09), vowel - 6)
        XCTAssertEqual(level(x, 0.3, 0.5), level(plain, 0.3, 0.5), accuracy: 0.5)      // the vowel itself is untouched
    }

    func testANasalMurmursThenOpens() throws {
        let x = try syllable(onset: m)
        let vowel = level(x, 0.3, 0.5)
        print("m: murmur \(level(x, 0.02, 0.06) - vowel) dB re vowel")
        // a murmur is as loud as the vowel but dull: the difference signal (the highs) drops
        XCTAssertGreaterThan(level(x, 0.02, 0.06), vowel - 12)
        XCTAssertLessThan(level(x, 0.02, 0.06, high: true), level(x, 0.3, 0.5, high: true) - 3)
    }

    func testACodaClosesTheSyllable() throws {
        let stop = try syllable(coda: ScoreConsonant(kind: .stop, voiced: false, locus: [250, 1700, 2700], hold: 0.05))
        let nasal = try syllable(coda: m)
        let vowel = level(stop, 0.2, 0.4)
        print("coda: stop \(level(stop, 0.56, 0.59) - vowel) dB, nasal \(level(nasal, 0.53, 0.58) - vowel) dB re vowel")
        XCTAssertLessThan(level(stop, 0.56, 0.59), vowel - 15)
        XCTAssertGreaterThan(level(nasal, 0.53, 0.58), vowel - 12)
        XCTAssertLessThan(level(nasal, 0.53, 0.58, high: true), level(nasal, 0.2, 0.4, high: true) - 3)
    }

    func testAFormantTrackMovesTheVowel() throws {
        // /i/ then /a/: F2 falls, so the 2–2.6 kHz band loses energy across the syllable.
        let track: [Float] = [300, 2300, 3000, 300, 2300, 3000, 850, 1300, 2700, 850, 1300, 2700]
        let x = try syllable(formants: track), flat = try syllable(formants: [850, 1300, 2700])
        XCTAssertNotEqual(x, flat)
        XCTAssertEqual(level(x, 0.45, 0.55), level(flat, 0.45, 0.55), accuracy: 1.0)
    }

    func testNoConsonantAndNoTrackIsTheOldVoice() throws {
        XCTAssertEqual(try syllable(), try syllable(onset: nil, coda: nil, formants: nil))
    }
}
