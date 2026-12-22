// Drawn formants as the voice sings them: applied to the rows the voice makes (times the voice's tract
// scale), without rebuilding the track's rows when only the drawing changes.

import XCTest
import IDTAPScore
import IdtapKlatt
@testable import IDTAPAudio

final class VocalFormantTests: XCTestCase {
    private let sr = 48_000.0

    private func part(f1 hz: Double? = nil) -> VocalPart {
        let n = VocalPart.frameCount(duration: 2)
        var f0 = [Double](repeating: 0, count: n), gain = f0
        for k in VocalPart.frames(start: 0.2, end: 1.8, count: n)! { f0[k] = 220; gain[k] = 1 }
        var p = VocalPart(f0: f0, gain: gain, spans: [VocalSpan(start: 0.2, end: 1.8, vowel: "a")])
        if let hz {
            var f1 = [Double](repeating: 0, count: n)
            for k in 60..<140 { f1[k] = hz }
            p.formants = [f1, [Double](repeating: 0, count: n), [Double](repeating: 0, count: n)]
        }
        return p
    }

    private func score(_ p: VocalPart) -> Score {
        var s = steadyScore(instrument: .vocalMale, hz: 220, duration: 2, points: 2, vowel: 0)
        s.tracks[0].vocal = p
        return s
    }

    func testTheSingerSingsTheDrawnFormant() throws {
        let voice = VocalVoice(tractScale: 1.1)
        let base = try XCTUnwrap(VocalStreamer.baseRows(part(), voice: voice))
        let s = try XCTUnwrap(VocalStreamer.makeSinger(part(f1: 350), voice: voice))
        defer { idtap_klatt_sing_free(s) }
        let edited = try XCTUnwrap(VocalStreamer.rows(of: s))
        let fb = VocalFormants.formants(rows: base.rows, frames: base.frames)
        let fe = VocalFormants.formants(rows: edited.rows, frames: edited.frames)
        XCTAssertEqual(fe[0][100], 350 * 1.1, accuracy: 0.01, "drawn Hz times the voice's tract scale")
        XCTAssertEqual(fe[1][100], fb[1][100], accuracy: 1e-9, "F2 is the voice's own")
        XCTAssertEqual(fe[0][30], fb[0][30], accuracy: 1e-9, "the voice's own outside the drawing")
        XCTAssertEqual(try XCTUnwrap(VocalStreamer.baseRows(part(f1: 350), voice: voice)).rows, base.rows)
        XCTAssertNotEqual(VocalStreamer.renderClip(part(f1: 350), voice: voice, sampleRate: sr),
                          VocalStreamer.renderClip(part(), voice: voice, sampleRate: sr))
    }

    func testTheSingerSingsTheConsonantLanes() throws {
        var p = part()
        let n = p.f0.count
        var lanes = [[Double]](repeating: [Double](repeating: -1, count: n), count: 5)
        for k in 80..<100 { lanes[0][k] = 0; lanes[2][k] = 1; lanes[3][k] = 6000 }   // an s: voiceless noise at 6 kHz
        p.consonants = lanes
        let s = try XCTUnwrap(VocalStreamer.makeSinger(p, voice: nil))
        defer { idtap_klatt_sing_free(s) }
        let r = try XCTUnwrap(VocalStreamer.rows(of: s))
        XCTAssertEqual(r.rows[14 * r.frames + 90], -99, "voiceless")
        let plain = VocalStreamer.renderClip(part(), voice: nil, sampleRate: sr)
        let drawn = VocalStreamer.renderClip(p, voice: nil, sampleRate: sr)
        XCTAssertNotEqual(plain, drawn)
        // in the s, mostly noise: many more sign changes than the sung vowel
        func crossings(_ a: ArraySlice<Float>) -> Int { zip(a, a.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count }
        let i0 = Int(0.85 * sr), i1 = Int(0.95 * sr)
        XCTAssertGreaterThan(crossings(drawn[i0..<i1]), 3 * crossings(plain[i0..<i1]))
    }

    func testChangingTheDrawingDoesNotRebuildTheTrack() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: score(part()))
        XCTAssertEqual(e.vocal.lastBuilt, [0])
        let plain = e.renderOffline(duration: 2)
        e.load(score: score(part(f1: 350)))
        XCTAssertEqual(e.vocal.lastBuilt, [], "the drawing goes on the kept rows")
        let drawn = e.renderOffline(duration: 2)
        XCTAssertNotEqual(drawn, plain)
        e.load(score: score(part()))
        XCTAssertEqual(e.vocal.lastBuilt, [])
        XCTAssertEqual(e.renderOffline(duration: 2), plain)
        let fresh = try AudioEngine(sampleRate: sr)
        fresh.load(score: score(part(f1: 350)))
        XCTAssertEqual(fresh.renderOffline(duration: 2), drawn, "a fresh build sings what the kept rows sang")
    }
}
