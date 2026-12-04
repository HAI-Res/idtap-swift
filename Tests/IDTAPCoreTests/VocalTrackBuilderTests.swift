// The vocal track handed to IDTAP's Klatt voice (VocalTrackBuilder → IDTAPScore.VocalPart).
//
// Fixtures/klatt_track_spec.json is what the Python client's `idtap.synthesis.voice.track_spec` writes for
// Fixtures/serialization_test.json; the web app checks its own port against the same file
// (idtap-platform src/ts/tests/klattVoice.test.ts), so the three apps hand the voice one track.

import XCTest
import IDTAPScore
@testable import IDTAPCore

final class VocalTrackBuilderTests: XCTestCase {

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func testIsTheTrackThePythonClientBuilds() throws {
        let piece = Piece.fromJSON(try JSONValue.parse(try fixture("serialization_test")))
        let got = VocalTrackBuilder.build(piece, track: 0)
        let want = try JSONDecoder().decode(VocalPart.self, from: try fixture("klatt_track_spec"))
        XCTAssertEqual(got.f0.count, want.f0.count)
        for i in 0..<min(got.f0.count, want.f0.count) {
            XCTAssertEqual(got.f0[i], want.f0[i], accuracy: 1e-9, "f0[\(i)]")
            XCTAssertEqual(got.gain[i], want.gain[i], accuracy: 1e-9, "gain[\(i)]")
        }
        XCTAssertEqual(got.spans.count, want.spans.count)
        for (g, w) in zip(got.spans, want.spans) {
            XCTAssertEqual(g.start, w.start, accuracy: 1e-9)
            XCTAssertEqual(g.end, w.end, accuracy: 1e-9)
            XCTAssertEqual(g.vowel, w.vowel); XCTAssertEqual(g.onset, w.onset); XCTAssertEqual(g.coda, w.coda)
            XCTAssertEqual(g.syllable == nil, w.syllable == nil)
            guard var gs = g.syllable, let ws = w.syllable else { continue }
            XCTAssertEqual(gs.start, ws.start, accuracy: 1e-9)
            XCTAssertEqual(gs.duration, ws.duration, accuracy: 1e-9)
            gs.start = ws.start; gs.duration = ws.duration
            XCTAssertEqual(gs, ws)
        }
        XCTAssertTrue(got.spans.contains { $0.syllable?.onset != nil && $0.onset != nil })
        XCTAssertEqual(got.female, want.female)
        XCTAssertEqual(got.seed, want.seed)
    }

    /// Five half-second trajectories (the fourth a silence), syllables anchored on the first, third and fifth.
    private func tierPiece() -> Piece {
        let raga = Raga(fundamental: 200)
        let sa = Pitch(swara: 0, fundamental: 200, ratios: raga.stratifiedRatios)
        let trajs = (0..<5).map { i in
            i == 3 ? Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 200)
                   : Trajectory(id: 0, pitches: [sa], durTot: 0.5, instrumentation: .vocalF)
        }
        var phrase = Phrase(trajectories: trajs, raga: raga, instrumentation: ["Vocal (F)"])
        let syllables: [[String: JSONValue]] = [
            ["onset": .string("h"), "nucleus": .string("a"), "coda": .string("n")],
            ["onset": .string("m"), "nucleus": .string("i"), "coda": .string("ng")],
            ["onset": .string("j"), "nucleus": .string("yu"), "coda": .string("t")]]
        phrase.syllables = syllables.enumerated().map { k, o in
            var o = o
            o["anchor"] = .object(["traj": .string(trajs[[0, 2, 4][k]].uniqueId), "t": .number(0)])
            return Syllable(json: o)
        }
        var piece = Piece(phrases: [phrase], raga: raga, instrumentation: [.vocalF])
        piece.system = TranscriptionSystem(json: .object(["phonology": .string("jyutping")]))
        return piece
    }

    func testSpansCarryTheSyllableTier() throws {
        let part = VocalTrackBuilder.build(tierPiece(), track: 0)
        XCTAssertTrue(part.female)
        XCTAssertEqual(part.f0.count, 251)
        XCTAssertEqual(part.spans.map(\.start), [0, 0.5, 1.0, 2.0], "the silence is not a span")
        // han is sung over two trajectories: the first sings the onset, the second the coda.
        let han = part.spans[0].syllable, han2 = part.spans[1].syllable
        XCTAssertEqual(han?.pack, "jyutping")
        XCTAssertEqual(han?.onset, ["h"]); XCTAssertEqual(han?.nucleus, "a"); XCTAssertEqual(han?.coda, ["n"])
        XCTAssertEqual(han?.start, 0); XCTAssertEqual(han?.duration ?? 0, 1.0, accuracy: 1e-12)
        XCTAssertEqual([han?.first, han?.last], [true, false])
        XCTAssertEqual([han2?.first, han2?.last], [false, true])
        // ming ends at the silence
        XCTAssertEqual(part.spans[2].syllable?.duration ?? 0, 0.5, accuracy: 1e-12)
        XCTAssertEqual(part.spans[3].syllable?.nucleus, "yu")
        // sung frames have the pitch, the silence has none
        XCTAssertEqual(part.f0[25], 200, accuracy: 1e-6)
        XCTAssertEqual(part.f0[175], 0)
        XCTAssertEqual(part.gain[25], 1)
    }

    /// The voice reads a one-key onset or coda as a string and a cluster as an array (idtap-klatt `Keys`).
    func testTheVoiceJSONWritesOneKeyAsAString() throws {
        let part = VocalTrackBuilder.build(tierPiece(), track: 0)
        let json = try JSONValue.parse(try JSONEncoder().encode(part))
        let syl = json["spans"]?.arrayValue?.first?["syllable"]
        XCTAssertEqual(syl?.string("onset"), "h")
        XCTAssertEqual(syl?.string("coda"), "n")
        XCTAssertEqual(try JSONDecoder().decode(VocalPart.self, from: try JSONEncoder().encode(part)), part)
        var cluster = part
        cluster.spans[0].syllable?.onset = ["s", "t"]
        let cj = try JSONValue.parse(try JSONEncoder().encode(cluster))
        XCTAssertEqual(cj["spans"]?.arrayValue?.first?["syllable"]?.strings("onset"), ["s", "t"])
    }

    /// A trajectory with a duration that is not a number (a damaged file) is left out: the ones around it keep
    /// their places and nothing traps on the way to a frame count.
    func testANonFiniteDurationIsSkipped() throws {
        for bad in [Double.infinity, .nan, -1] {
            var piece = tierPiece()
            piece.phraseGrid[0][0].trajectoryGrid[0][1].durTot = bad
            let part = VocalTrackBuilder.build(piece, track: 0)
            XCTAssertEqual(part.spans.map(\.start), [0, 0.5, 1.5], "durTot \(bad)")
            XCTAssertEqual(part.f0.count, 251)
            XCTAssertTrue(part.f0.allSatisfy(\.isFinite) && part.gain.allSatisfy(\.isFinite))
            XCTAssertEqual(part.f0[25], 200, accuracy: 1e-6)
            for span in part.spans {
                XCTAssertTrue(span.end.isFinite)
                XCTAssertTrue(span.syllable.map { $0.start.isFinite && $0.duration.isFinite } ?? true)
            }
            XCTAssertNoThrow(try JSONEncoder().encode(part))
            XCTAssertEqual(ScoreBuilder.build(piece).tracks[0].vocal, part, "the whole score builds too")
        }
    }

    func testANonFinitePieceDurationIsIgnored() throws {
        for bad in [Double.infinity, .nan] {
            var piece = tierPiece()
            piece.durTot = bad
            XCTAssertEqual(VocalTrackBuilder.build(piece, track: 0).f0.count, 251, "durTot \(bad)")
        }
    }

    func testFrameArithmeticTakesAnyDouble() {
        for bad in [Double.infinity, -.infinity, .nan, -5, 1e300] {
            XCTAssertGreaterThanOrEqual(VocalPart.frameCount(duration: bad), 2)
            XCTAssertNil(VocalPart.frames(start: bad, end: bad, count: 100), "\(bad)")
            _ = VocalPart.frames(start: 0, end: bad, count: 100)
            _ = VocalPart.frames(start: bad, end: 1, count: 100)
        }
        XCTAssertEqual(VocalPart.frames(start: 0, end: 1e300, count: 100), 0...99)
        XCTAssertEqual(VocalPart.frameCount(duration: 2), 201)
        let seg = ScoreSegment(start: 0, duration: .infinity, logFreq: [7, 7])
        let good = ScoreSegment(start: 0.5, duration: 0.5, logFreq: [7, .nan, 7])
        let part = VocalPart(segments: [good, seg], duration: .nan, female: false, seed: 0)
        XCTAssertEqual(part.f0.count, 101)
        XCTAssertEqual(part.spans.count, 1)
        XCTAssertTrue(part.f0.allSatisfy(\.isFinite))
    }
}
