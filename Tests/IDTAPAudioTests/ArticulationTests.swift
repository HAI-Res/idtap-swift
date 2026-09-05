// Sitar articulations, against Synths.vue playSitarArticulations (Synths.vue:710-752).
//
// The web sends the same excitation burst for pluck, hammer-off, hammer-on and slide, differing
// only in amplitude (0.5 / 0.5 / 0.3 / 0.1), which Core has already resolved into the Score. A
// dampen instead dips the loop filter's cutoff to zero over 25 ms, holds it there for 25 ms and
// restores it over 5 ms. A consonant is a vocal boundary and means nothing on a string.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class ArticulationTests: XCTestCase {

    private func sitarScore(_ arts: [ScoreArticulation], duration: Double = 2.0) -> Score {
        let seg = ScoreSegment(start: 0, duration: duration,
                               logFreq: [Float](repeating: lg(220), count: 401),
                               articulations: arts, fromSilence: true, toSilence: true)
        return Score(duration: duration,
                     tracks: [ScoreTrack(instrument: .sitar, instrumentationName: "Sitar",
                                         strings: [ScoreString(segments: [seg])])])
    }

    private func render(_ arts: [ScoreArticulation], duration: Double = 2.0) throws -> [Float] {
        let e = try AudioEngine(sampleRate: 48_000)
        e.load(score: sitarScore(arts, duration: duration))
        return e.renderOffline(duration: duration)
    }

    /// The burst amplitude is the only thing that separates the four excitation articulations,
    /// so the string's energy has to order the same way.
    func testExcitationAmplitudesOrderAsTheWebSetsThem() throws {
        var energies: [(ArticulationKind, Float, Double)] = []
        for (kind, amp) in [(ArticulationKind.pluck, Float(0.5)),
                            (.hammerOff, 0.5), (.hammerOn, 0.3), (.slide, 0.1)] {
            let out = try render([ScoreArticulation(time: 0.1, kind: kind, amplitude: amp)],
                                 duration: 0.6)
            energies.append((kind, amp, rms(out[9_600..<28_800])))
        }
        for (kind, _, energy) in energies {
            XCTAssertGreaterThan(energy, 0, "\(kind) excited nothing")
        }
        let byAmplitude = energies.sorted { $0.1 < $1.1 }.map(\.2)
        XCTAssertEqual(byAmplitude, byAmplitude.sorted(),
                       "energy does not follow burst amplitude: \(energies)")
        // 0.5 and 0.5 are the same gesture with the same seed, so they must be identical.
        XCTAssertEqual(energies[0].2, energies[1].2, accuracy: 1e-9,
                       "pluck and hammer-off differ despite the same amplitude")
    }

    func testDampenSilencesTheStringAndThenReleasesIt() throws {
        let out = try render([
            ScoreArticulation(time: 0.10, kind: .pluck, amplitude: 0.5),
            ScoreArticulation(time: 0.50, kind: .dampen, amplitude: 0),
            ScoreArticulation(time: 1.00, kind: .pluck, amplitude: 0.5),
        ])
        let ringing = rms(out[19_200..<24_000])       // 0.40 – 0.50 s, before the dampen
        let damped = rms(out[26_400..<28_800])        // 0.55 – 0.60 s, cutoff held at zero
        let afterwards = rms(out[50_400..<55_200])    // 1.05 – 1.15 s, the second pluck
        XCTAssertLessThan(damped, ringing * 0.05, "dampen left \(damped) against \(ringing)")
        XCTAssertGreaterThan(afterwards, ringing * 0.5,
                             "the cutoff was not restored: \(afterwards) against \(ringing)")
    }

    /// The web reads the live cutoff when a dampen fires and restores that, so a dampen landing
    /// inside another one restores zero and kills the string for good. The port restores the
    /// base cutoff instead; this is the test that pins that decision.
    func testOverlappingDampensDoNotKillTheString() throws {
        let out = try render([
            ScoreArticulation(time: 0.10, kind: .pluck, amplitude: 0.5),
            ScoreArticulation(time: 0.50, kind: .dampen, amplitude: 0),
            ScoreArticulation(time: 0.52, kind: .dampen, amplitude: 0),
            ScoreArticulation(time: 1.00, kind: .pluck, amplitude: 0.5),
        ])
        let afterwards = rms(out[50_400..<55_200])
        XCTAssertGreaterThan(afterwards, 0.001, "the string never came back: \(afterwards)")
    }

    func testConsonantDoesNotExciteAString() throws {
        let out = try render([ScoreArticulation(time: 0.25, kind: .consonant, amplitude: 0.5)],
                             duration: 0.6)
        XCTAssertEqual(peakLevel(out), 0, accuracy: 1e-9,
                       "a vocal consonant plucked the sitar")
    }

    /// The measured decay of a damped string, so a change to the loop or the envelope has to
    /// justify itself. Cutoff → 0 over 25 ms, held 25 ms, back over 5 ms; the delay line still
    /// has to drain what is circulating in it, which takes another few tens of milliseconds.
    func testDampenDecayProfile() throws {
        let out = try render([
            ScoreArticulation(time: 0.10, kind: .pluck, amplitude: 0.5),
            ScoreArticulation(time: 0.60, kind: .dampen, amplitude: 0),
        ], duration: 1.2)
        let before = rms(out[28_320..<28_800])        // 0.590 – 0.600 s
        let after60ms = rms(out[31_680..<32_640])     // 0.660 – 0.680 s
        let after200ms = rms(out[38_400..<43_200])    // 0.800 – 0.900 s
        XCTAssertGreaterThan(before, 0.01, "the string was not ringing to begin with")
        XCTAssertLessThan(after60ms, before * 0.1,
                          "60 ms after the dampen: \(after60ms) against \(before)")
        XCTAssertLessThan(after200ms, before * 0.005,
                          "200 ms after the dampen: \(after200ms) against \(before)")
    }
}
