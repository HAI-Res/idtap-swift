// Consonants and syllables on the vocal voice (ScoreTrack.vocal: VocalSpan.onset / .coda / .syllable).
//
// The gestures themselves are the voice's front end (idtap-klatt, tested there against the Python client's
// renderer); these check that a track's consonants and syllable keys reach it through the engine.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class ConsonantTests: XCTestCase {

    /// One sung note from 0.3 s to 0.9 s of a 1.2 s track at 220 Hz. A consonant's closure lies before the
    /// note (a singer closes before the beat), which is why the note does not start at 0.
    private func syllable(onset: String? = nil, coda: String? = nil, vowel: String? = "a",
                          syllable: VocalSyllable? = nil) throws -> [Float] {
        let start = 0.3, end = 0.9, total = 1.2
        var score = glideScore(instrument: .vocalFemale, fromHz: 220, toHz: 220, duration: total, vowel: 0)
        let n = VocalPart.frameCount(duration: total)
        var f0 = [Double](repeating: 0, count: n), gain = f0
        for k in VocalPart.frames(start: start, end: end, count: n)! { f0[k] = 220; gain[k] = 1 }
        score.tracks[0].vocal = VocalPart(f0: f0, gain: gain,
                                          spans: [VocalSpan(start: start, end: end, vowel: vowel, onset: onset, coda: coda,
                                                            syllable: syllable)], female: true)
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: score)
        let out = e.renderOffline(duration: total)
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

    /// Level (dB) of the partial at `hz` over 0.45–0.75 s.
    private func harmonic(_ x: [Float], _ hz: Double) -> Double {
        var re = 0.0, im = 0.0
        for i in Int(0.45 * 48_000)..<Int(0.75 * 48_000) {
            let p = 2 * Double.pi * hz * Double(i) / 48_000
            re += Double(x[i]) * cos(p); im += Double(x[i]) * sin(p)
        }
        return 10 * log10(re * re + im * im + 1e-30)
    }

    func testAPlainNoteIsSilentUntilItStarts() throws {
        let x = try syllable()
        XCTAssertLessThan(level(x, 0.10, 0.29), -90)
        XCTAssertGreaterThan(level(x, 0.40, 0.80), -35)
        XCTAssertLessThan(level(x, 1.00, 1.15), -90)
    }

    func testAFricativeOnsetHissesBeforeTheNote() throws {
        let s = try syllable(onset: "s")
        XCTAssertGreaterThan(level(s, 0.20, 0.30), -65, "frication before the note")
        // hiss, not voice: differencing it loses almost nothing, where the vowel loses ~17 dB
        XCTAssertGreaterThan(level(s, 0.20, 0.30, high: true), level(s, 0.20, 0.30) - 8)
        XCTAssertLessThan(level(s, 0.40, 0.80, high: true), level(s, 0.40, 0.80) - 12)
    }

    func testAnAspiratedStopHoldsSilenceThenDelaysTheVoice() throws {
        let plain = try syllable(), p = try syllable(onset: "pʰ")
        XCTAssertLessThan(level(p, 0.10, 0.29), -90, "the closure")
        XCTAssertLessThan(level(p, 0.30, 0.35), level(plain, 0.30, 0.35) - 3, "aspiration before full voice")
        XCTAssertEqual(level(p, 0.50, 0.80), level(plain, 0.50, 0.80), accuracy: 2, "then the same vowel")
    }

    func testANasalOnsetMurmursBeforeTheNote() throws {
        let m = try syllable(onset: "m")
        XCTAssertGreaterThan(level(m, 0.20, 0.30), -50, "the murmur")
        XCTAssertLessThan(level(m, 0.20, 0.30), level(m, 0.40, 0.80) - 5, "quieter than the vowel")
        XCTAssertLessThan(level(m, 0.20, 0.30, high: true), level(m, 0.20, 0.30) - 20, "and dark")
    }

    func testAnUnreleasedStopCodaCutsTheNoteShort() throws {
        let plain = try syllable(), t = try syllable(coda: "t̚")
        XCTAssertEqual(level(t, 0.50, 0.75), level(plain, 0.50, 0.75), accuracy: 2)
        XCTAssertLessThan(level(t, 0.85, 0.90), level(plain, 0.85, 0.90) - 25)
    }

    func testANasalCodaDarkensTheEndOfTheNote() throws {
        let plain = try syllable(), m = try syllable(coda: "m")
        XCTAssertGreaterThan(level(m, 0.85, 0.90), level(plain, 0.85, 0.90) - 12, "still voiced")
        XCTAssertLessThan(level(m, 0.85, 0.90, high: true), level(plain, 0.85, 0.90, high: true) - 10, "but closed")
    }

    /// A syllable of the tier: its pack keys are what is sung (here Cantonese `s` + `i` + `t`), whatever the
    /// trajectory's own legacy consonants say.
    func testASyllablesPackKeysReachTheVoice() throws {
        let plain = try syllable()
        let sit = try syllable(syllable: VocalSyllable(start: 0.3, duration: 0.6, pack: "jyutping", onset: ["s"],
                                                       nucleus: "i", coda: ["t"]))
        XCTAssertGreaterThan(level(sit, 0.20, 0.30), -65, "the onset")
        XCTAssertLessThan(level(sit, 0.85, 0.90), level(plain, 0.85, 0.90) - 25, "the stop coda")
        // [i], not [a]: the first formant sits on the fundamental, where [a] has it on the third and fourth
        // harmonics.
        func tilt(_ x: [Float]) -> Double { harmonic(x, 220) - max(harmonic(x, 660), harmonic(x, 880)) }
        XCTAssertGreaterThan(tilt(sit), 6)
        XCTAssertLessThan(tilt(plain), -6)
    }
}
