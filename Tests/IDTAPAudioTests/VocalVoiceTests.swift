// Voice presets on the Klatt voice (AudioEngine.setVoice): the four render parameters of
// atsl.preset (HAI-Res/autotranscribe-synth-loss) do what that reference does to the voice.
//
// Reference numbers: the same measurements on atsl's own render (klatt_kernel_v4 through
// preset.apply_voice / render_arrays, the same 90→200 Hz /a/ glide, atsl e8c1f59, 2026-11-09):
// tilt 12 dB → 3 kHz band 8.2 dB down relative to 200–400 Hz (the aspiration noise is added
// after the tilt filter, so it is less than 12); open phase 0.5 → high band 1.0 dB up relative
// to the low band; bandwidth ×2 → F1 peak-to-dip 12.0 → 7.9 dB.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class VocalVoiceTests: XCTestCase {

    private func render(_ voice: VocalVoice?, vowel: Int32 = 0, from: Double = 90, to: Double = 200) throws -> [Float] {
        let e = try AudioEngine(sampleRate: 48_000)
        if let voice { e.setVoice(track: 0, voice) }
        e.load(score: glideScore(instrument: .vocalMale, fromHz: from, toHz: to, duration: 2.0, vowel: vowel))
        let out = e.renderOffline(duration: 2.0)
        XCTAssertTrue(allFinite(out))
        return out
    }

    /// Mean power (dB) in [lo, hi] Hz of samples 0.5–1.9 s (past the onglide).
    private func bandDb(_ x: [Float], _ lo: Double, _ hi: Double) -> Double {
        let start = 24_000, count = 65_536
        var re = [Double](repeating: 0, count: count), im = [Double](repeating: 0, count: count)
        for i in 0..<count where start + i < x.count {
            re[i] = Double(x[start + i]) * (0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(count - 1)))
        }
        fft(real: &re, imag: &im)
        let bin = 48_000.0 / Double(count)
        var sum = 0.0, n = 0
        for k in Int(lo / bin)...Int(hi / bin) { sum += re[k] * re[k] + im[k] * im[k]; n += 1 }
        return 10 * log10(sum / Double(max(n, 1)) + 1e-30)
    }

    func testTheNeutralVoiceIsTheDefaultVoiceSampleForSample() throws {
        XCTAssertEqual(try render(nil), try render(.neutral))
    }

    func testANonFiniteVoiceIsIgnored() throws {
        XCTAssertEqual(try render(VocalVoice(openPhase: .nan)), try render(.neutral))
        // The track keeps the voice it had.
        let e = try AudioEngine(sampleRate: 48_000)
        e.setVoice(track: 0, VocalVoice(tiltDb: 12))
        e.setVoice(track: 0, VocalVoice(tiltDb: .infinity))
        e.load(score: glideScore(instrument: .vocalMale, fromHz: 90, toHz: 200, duration: 2.0, vowel: 0))
        XCTAssertEqual(e.renderOffline(duration: 2.0), try render(VocalVoice(tiltDb: 12)))
    }

    /// Clicking a dot auditions it in the voice playback uses: the vocal track's preset.
    func testTheAuditionSingsInTheTracksVoice() throws {
        func audition(_ voice: VocalVoice?) throws -> [Float] {
            let e = try AudioEngine(sampleRate: 48_000)
            e.load(score: glideScore(instrument: .vocalMale, fromHz: 150, toHz: 150, duration: 2.0, vowel: 0))
            if let voice { e.setVoice(track: 0, voice) }
            _ = e.renderOffline(duration: 0.02, restart: false)      // swaps the score in (paused: silent)
            e.audition(instrument: .vocalMale, frequency: 150, duration: 2.0)
            let out = e.renderOffline(duration: 2.0, restart: false)
            XCTAssertTrue(allFinite(out))
            return out
        }
        let base = try audition(nil), dark = try audition(VocalVoice(tiltDb: 12))
        let drop = (bandDb(base, 2_800, 3_200) - bandDb(base, 200, 400)) - (bandDb(dark, 2_800, 3_200) - bandDb(dark, 200, 400))
        XCTAssertGreaterThan(drop, 5, "3 kHz relative drop \(drop) dB with the track's 12 dB tilt")
        XCTAssertEqual(try audition(.neutral), base)
    }

    func testTractScaleMovesTheFormants() throws {
        let base = formantPeaks(try render(.neutral), sampleRate: 48_000, from: 24_000, count: 65_536, smoothHz: 300, minHz: 200)
        let scaled = formantPeaks(try render(VocalVoice(tractScale: 1.2)), sampleRate: 48_000, from: 24_000, count: 65_536,
                                  smoothHz: 300, minHz: 200, maxHz: 4200)
        XCTAssertGreaterThanOrEqual(base.count, 4); XCTAssertGreaterThanOrEqual(scaled.count, 4)
        // Each of F1..F4 has a peak at 1.2 times its place. Matched by nearest peak, not by rank: the source has a
        // small fixed bump near 2.35 kHz that F3 covers in the neutral voice and uncovers once it moves up.
        for i in 0..<4 {
            let want = base[i] * 1.2
            let got = scaled.min { abs($0 - want) < abs($1 - want) }!
            XCTAssertEqual(got / base[i], 1.2, accuracy: 0.05, "F\(i + 1): \(Int(base[i])) → \(Int(got))")
        }
    }

    func testTiltDarkensTheVoiceAsTheReferenceDoes() throws {
        let base = try render(.neutral), dark = try render(VocalVoice(tiltDb: 12))
        // Relative to the low band (where the one-pole barely acts), the 3 kHz band drops ~12 dB.
        let drop = (bandDb(base, 2_800, 3_200) - bandDb(base, 200, 400)) - (bandDb(dark, 2_800, 3_200) - bandDb(dark, 200, 400))
        XCTAssertEqual(drop, 8.2, accuracy: 1.5, "3 kHz relative drop \(drop) dB (reference 8.2)")
    }

    func testAShorterOpenPhaseIsBrighterAsTheReferenceIs() throws {
        let base = try render(.neutral), bright = try render(VocalVoice(openPhase: 0.5))
        let gain = (bandDb(bright, 1_500, 4_000) - bandDb(bright, 100, 400)) - (bandDb(base, 1_500, 4_000) - bandDb(base, 100, 400))
        XCTAssertEqual(gain, 1.0, accuracy: 0.6, "high band vs low band, open phase 0.5 vs 0.7: \(gain) dB (reference 1.0)")
    }

    func testWiderBandwidthsFlattenTheFormantPeaks() throws {
        // F1 of 'a' is ~620-700 Hz; compare its peak with the dip between F1 and F2.
        func contrast(_ x: [Float]) -> Double { bandDb(x, 600, 750) - bandDb(x, 850, 950) }
        let base = try render(.neutral), wide = try render(VocalVoice(bandwidthScale: 2.0))
        XCTAssertEqual(contrast(base) - contrast(wide), 12.0 - 7.9, accuracy: 1.5,
                       "F1 peak-to-dip \(contrast(base)) → \(contrast(wide)) dB (reference 12.0 → 7.9)")
    }

    func testReadsAnAtslPreset() throws {
        let json = """
        {"name": "x", "render": {"open_phase_ratio": 0.53, "tilt_db": 13.6, "tract_scale": 1.13, "b_scale": 0.81, "f0_center_hz": 208}}
        """.data(using: .utf8)!
        XCTAssertEqual(try VocalVoice.fromPreset(json), VocalVoice(openPhase: 0.53, tiltDb: 13.6, tractScale: 1.13, bandwidthScale: 0.81))
        XCTAssertEqual(try VocalVoice.fromPreset(json, trust: .voice), VocalVoice(openPhase: 0.53, bandwidthScale: 0.81))
        XCTAssertThrowsError(try VocalVoice.fromPreset(Data("{}".utf8)))
    }
}
