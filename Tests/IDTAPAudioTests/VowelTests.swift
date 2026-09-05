// The Klatt cascade puts its formants where the table says.
//
// The vowel table is the web app's (Synths.vue:104-120), mapped through `vpIdxs`, and it is the
// one thing about the voice that a listener would notice immediately if it drifted: get F1 and
// F2 wrong and the vowel is a different vowel. So every one of the eleven is measured.
//
// Measuring formants from a synthesised voice needs a little care, and the trick used here is on
// the synthesis side rather than the analysis side: render each vowel over a pitch glide wide
// enough (90 → 200 Hz, better than an octave) that every harmonic band from the second upwards
// overlaps its neighbour. The harmonic comb fills in, the fixed formant envelope does not move,
// and a smoothed spectrum then peaks where the resonators are.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class VowelTests: XCTestCase {

    private static let names = ["a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"]

    private func measuredFormants(vowel: Int32) throws -> [Double] {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: glideScore(instrument: .vocalMale, fromHz: 90, toHz: 200,
                                 duration: 2.0, vowel: vowel))
        let out = e.renderOffline(duration: 2.0)
        XCTAssertTrue(allFinite(out))
        // From 0.5 s, well past the 300 ms onglide, so the formants are at the table's end set.
        return formantPeaks(out, sampleRate: 48_000, from: 24_000, count: 65_536,
                            smoothHz: 300, minHz: 200)
    }

    func testEveryVowelLandsOnItsTableFormants() throws {
        for vowel in Int32(0)..<11 {
            let expected = vowelEndFormants[Int(vowel)]
            let peaks = try measuredFormants(vowel: vowel)
            let name = Self.names[Int(vowel)]
            XCTAssertGreaterThanOrEqual(peaks.count, 3, "vowel \(name): found only \(peaks)")
            guard peaks.count >= 3 else { continue }
            // F3 is not driven independently by the app, but it is in the table and the cascade
            // should still put it where the table says.
            for (i, label) in ["F1", "F2", "F3"].enumerated() {
                XCTAssertEqual(peaks[i], expected[i], accuracy: expected[i] * 0.10,
                               "vowel \(name) \(label): measured \(Int(peaks[i])), table \(Int(expected[i]))")
            }
        }
    }

    /// Synths.vue:1041-1049 ramps each formant from the table's first set to its second over
    /// 300 ms at every note start. 'ē' moves F2 from 1720 to 2020, which is the widest onglide
    /// in the table and the one worth pinning.
    func testTheThreeHundredMillisecondOnglideMovesF2() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: steadyScore(instrument: .vocalMale, hz: 100, duration: 1.5,
                                  points: 301, vowel: 6))
        let out = e.renderOffline(duration: 1.5)

        // A short window early in the note, before the ramp has gone far, and a long one after.
        let early = spectralPeakHz(out, sampleRate: 48_000, from: 960, count: 4_800,
                                   minHz: 1_400, maxHz: 2_400)
        let late = spectralPeakHz(out, sampleRate: 48_000, from: 33_600, count: 24_000,
                                  minHz: 1_400, maxHz: 2_400)
        XCTAssertGreaterThan(late - early, 150,
                             "F2 moved from \(Int(early)) to \(Int(late)); the onglide is missing")
        XCTAssertEqual(late, 2020, accuracy: 202, "settled F2 at \(Int(late))")
    }

    /// Rows 1 and 3 of the table hold their start set — the web deliberately suppresses the
    /// onglide for 'i' and 'ai' — so those two must not move.
    func testHeldVowelsDoNotGlide() throws {
        for (vowel, expectedF2) in [(Int32(2), 1800.0), (Int32(7), 1680.0)] {
            let e = try AudioEngine(sampleRate: 48_000)
            e.load(score: steadyScore(instrument: .vocalMale, hz: 100, duration: 1.5,
                                      points: 301, vowel: vowel))
            let out = e.renderOffline(duration: 1.5)
            let early = spectralPeakHz(out, sampleRate: 48_000, from: 960, count: 4_800,
                                       minHz: 1_300, maxHz: 2_400)
            let late = spectralPeakHz(out, sampleRate: 48_000, from: 33_600, count: 24_000,
                                      minHz: 1_300, maxHz: 2_400)
            XCTAssertEqual(early, late, accuracy: 120,
                           "vowel \(Self.names[Int(vowel)]) glided from \(Int(early)) to \(Int(late))")
            XCTAssertEqual(late, expectedF2, accuracy: expectedF2 * 0.10,
                           "vowel \(Self.names[Int(vowel)]) F2 settled at \(Int(late))")
        }
    }
}
