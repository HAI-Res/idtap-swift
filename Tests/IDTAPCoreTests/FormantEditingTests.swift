// Formants drawn by hand: three lanes of trajectories on a vocal track, kept in the file and handed to the
// voice per frame; and the drawn values applied to the voice's rows (VocalFormants).

import XCTest
import IDTAPScore
@testable import IDTAPCore

final class FormantEditingTests: XCTestCase {

    /// A vocal track: two seconds, one note.
    private func piece(_ instrument: Instrument = .vocalM) -> Piece {
        let raga = Raga(fundamental: 200)
        let sa = Pitch(swara: 0, fundamental: 200, ratios: raga.stratifiedRatios)
        let phrase = Phrase(trajectories: [Trajectory(id: 0, pitches: [sa], durTot: 2, instrumentation: instrument)],
                            raga: raga, instrumentation: [instrument.rawValue])
        var p = Piece(phrases: [phrase], raga: raga, instrumentation: [instrument])
        p.durTot = 2
        return p
    }

    private func lane(_ p: Piece, _ q: Int) -> FormantLane { p.formantTrack(0).lanes[q] }

    func testALaneIsDrawnIntoSilenceAndCoversThePiece() throws {
        var l = FormantLane().normalized(duration: 2)
        XCTAssertEqual(l.trajectories, [.silence(2)])
        try l.insert(FormantTrajectory(id: 1, hz: [500, 800], durTot: 0.5), at: 0.5)
        XCTAssertEqual(l.trajectories.map(\.id), [12, 1, 12])
        XCTAssertEqual(l.starts, [0, 0.5, 1.0])
        XCTAssertEqual(l.duration, 2, accuracy: 1e-12)
        XCTAssertNil(l.value(at: 0.2))
        XCTAssertEqual(l.value(at: 0.5) ?? 0, 500, accuracy: 1e-6)
        XCTAssertEqual(l.value(at: 0.75) ?? 0, exp((log(500.0) + log(800)) / 2), accuracy: 1, "a simple bend is half-way at the middle")
        // not over a drawn one
        XCTAssertThrowsError(try l.insert(FormantTrajectory(id: 0, hz: [600], durTot: 0.3), at: 0.8))
        XCTAssertThrowsError(try l.insert(FormantTrajectory(id: 0, hz: [600], durTot: 0.6), at: 0.2), "runs into the drawn one")
        // removing it leaves one silence
        l.remove(at: 1)
        XCTAssertEqual(l.trajectories, [.silence(2)])
    }

    func testEveryShapeIsAPitchShape() throws {
        for id in FormantTrajectory.shapes {
            let t = FormantTrajectory(id: 1, hz: [400, 900], durTot: 1).retyped(id)
            XCTAssertTrue(FormantTrajectory.pointCount(id).contains(t.hz.count), "shape \(id)")
            XCTAssertEqual(t.value(at: 0) ?? 0, 400, accuracy: 1e-6, "shape \(id) starts at its first point")
            if id != 0 { XCTAssertEqual(t.value(at: 1) ?? 0, 900, accuracy: 1e-6, "shape \(id) ends at its last point") }
            // the same curve as the pitch trajectory of that shape
            let pitch = Trajectory(id: id, pitches: t.hz.map { Pitch(fundamental: $0) }, durTot: 1, durArray: t.durArray)
            for x in stride(from: 0.0, through: 1, by: 0.1) { XCTAssertEqual(t.value(at: x) ?? 0, pitch.compute(x), accuracy: 1e-9) }
        }
    }

    func testHandlesMovePointsAndBoundaries() throws {
        var l = FormantLane().normalized(duration: 2)
        try l.insert(FormantTrajectory(id: 6, hz: [500, 900, 600], durTot: 0.6, durArray: [0.5, 0.5]), at: 0.4)
        l.setHz(at: 1, handle: 1, 1000)
        XCTAssertEqual(l.trajectories[1].hz, [500, 1000, 600])
        // the inner point in time: 0.4 + 0.15 → shares 0.25 / 0.75
        l.moveHandle(at: 1, handle: 1, to: 0.55)
        XCTAssertEqual(l.trajectories[1].durArray?[0] ?? 0, 0.25, accuracy: 1e-9)
        // the start later: the silence before grows, the trajectory shrinks, the end stays
        l.moveHandle(at: 1, handle: 0, to: 0.5)
        XCTAssertEqual(l.starts[1], 0.5, accuracy: 1e-9)
        XCTAssertEqual(l.starts[1] + l.trajectories[1].durTot, 1.0, accuracy: 1e-9)
        XCTAssertEqual((l.trajectories[1].durArray ?? []).reduce(0, +), 1, accuracy: 1e-9)
        // the end past the next silence's end is held a minimum short of it
        l.moveHandle(at: 1, handle: 2, to: 5)
        XCTAssertEqual(l.duration, 2, accuracy: 1e-9)
        XCTAssertEqual(l.trajectories[2].durTot, FormantLane.minDuration, accuracy: 1e-9)
    }

    func testTheTrackIsKeptInTheFileAndSentToTheVoice() throws {
        var p = piece()
        var ft = p.formantTrack(0)
        try ft.lanes[0].normalized(duration: 2).with { try $0.insert(FormantTrajectory(id: 0, hz: [450], durTot: 1), at: 0.5) }.assign(to: &ft.lanes[0])
        ft.lanes[2] = FormantLane([.silence(1), FormantTrajectory(id: 1, hz: [2400, 2800], durTot: 1)])
        ft.voice = FileVoice(openPhase: 0.6, tiltDb: 3, tractScale: 1.1, bandwidthScale: 1.2)
        try p.setFormantTrack(0, ft)
        let again = Piece.fromJSON(try JSONValue.parse(p.toJSON().serialized()))
        let back = again.formantTrack(0)
        XCTAssertEqual(back.voice, ft.voice)
        XCTAssertEqual(back.lanes[0].trajectories.map(\.id), [12, 0, 12])
        XCTAssertEqual(back.lanes[1].trajectories, [.silence(2)])
        XCTAssertEqual(back.lanes[2].trajectories[1].hz, [2400, 2800])
        // to the voice: Hz per frame, 0 where silent; F2 has nothing drawn
        let part = VocalTrackBuilder.build(again, track: 0)
        let f = try XCTUnwrap(part.formants)
        XCTAssertEqual(f[0][100], 450, accuracy: 1e-9); XCTAssertEqual(f[0][20], 0); XCTAssertEqual(f[0][180], 0)
        XCTAssertTrue(f[1].allSatisfy { $0 == 0 })
        XCTAssertEqual(f[2][100], 2400, accuracy: 1e-6)
        // not in the voice's JSON
        let json = String(decoding: try JSONEncoder().encode(part), as: UTF8.self)
        XCTAssertFalse(json.contains("formants"))
        // an empty track leaves no key; only vocal tracks take one
        try p.setFormantTrack(0, FormantTrack())
        XCTAssertNil(p.extra["formantTracks"])
        var sitar = piece(.sitar)
        XCTAssertThrowsError(try sitar.setFormantTrack(0, ft))
    }

    func testAFreshTrackHasSilenceToDrawInto() throws {
        var p = piece()
        var ft = p.formantTrack(0)
        XCTAssertEqual(ft.lanes[0].trajectories, [.silence(2)])
        XCTAssertTrue(ft.isEmpty)
        try ft.lanes[1].insert(FormantTrajectory(id: 1, hz: [1000, 1500], durTot: 0.5), at: 0.3)
        try p.setFormantTrack(0, ft)
        XCTAssertEqual(p.formantTrack(0).lanes[1].trajectories.map(\.id), [12, 1, 12])
    }

    func testDeletingATrackRenumbersTheOthers() throws {
        var p = piece()
        p.extra["formantTracks"] = .object(["0": .object([:]), "2": FormantTrack(voice: FileVoice(tractScale: 1.2)).json])
        p.renumberFormantTracks(removing: 1)
        XCTAssertEqual(p.formantTrack(1).voice?.tractScale, 1.2)
        XCTAssertNotNil(p.extra["formantTracks"]?.objectValue?["0"])
        XCTAssertNil(p.extra["formantTracks"]?.objectValue?["2"])
    }

    // MARK: Rows

    /// Rows with steady F1–F4 where the voice sings (frames 10..<n-10), 0 elsewhere.
    private func rows(frames: Int, f: [Double] = [600, 1200, 2500, 3500]) -> [Double] {
        var r = [Double](repeating: 0, count: VocalFormants.rowCount * frames)
        for k in 10..<(frames - 10) { for q in 0..<4 { r[(2 + q) * frames + k] = f[q] } }
        for k in 0..<frames { r[k] = 200 }
        return r
    }

    func testDrawnFormantsReplaceTheVoicesWithAFadeAtTheEdges() {
        let n = 101
        var part = VocalPart(f0: [Double](repeating: 200, count: n), gain: [Double](repeating: 1, count: n), spans: [])
        var f1 = [Double](repeating: 0, count: n)
        for k in 30..<60 { f1[k] = 400 }
        part.formants = [f1, [Double](repeating: 0, count: n), [Double](repeating: 0, count: n)]
        var r = rows(frames: n)
        XCTAssertTrue(VocalFormants.apply(part, rows: &r, frames: n, tractScale: 1.1))
        let f = VocalFormants.formants(rows: r, frames: n)
        XCTAssertEqual(f[0][45], 440, accuracy: 1e-6, "drawn Hz times the tract scale")
        XCTAssertEqual(f[0][20], 600); XCTAssertEqual(f[0][80], 600, "the voice's own outside")
        XCTAssertEqual(f[1][45], 1200, "F2 is not drawn"); XCTAssertEqual(f[0][95], 0, "empty frames stay empty")
        // a fade, not a jump, at each edge
        XCTAssertTrue(f[0][28] < 600 && f[0][28] > 440)
        XCTAssertTrue(f[0][30] < 600 && f[0][30] > 440)
        XCTAssertEqual(f[0][32], 440, accuracy: 1e-6)
        XCTAssertEqual(Array(r[0..<n]), [Double](repeating: 200, count: n), "f0 is not touched")
    }

    func testFormantsStayInOrder() {
        let o = VocalFormants.ordered([1500, 1400, 1450, 1500])
        XCTAssertLessThanOrEqual(o[0] * VocalFormants.minSpacing, o[1] + 1e-9)
        XCTAssertLessThanOrEqual(o[1] * VocalFormants.minSpacing, o[2] + 1e-9)
        XCTAssertLessThan(o[2], o[3])
    }

    func testAClipStartsAtZero() {
        let n = 301
        var part = VocalPart(f0: (0..<n).map(Double.init), gain: [Double](repeating: 1, count: n),
                             spans: [VocalSpan(start: 0.5, end: 1.0), VocalSpan(start: 1.2, end: 2.0), VocalSpan(start: 2.5, end: 2.9)])
        part.formants = [(0..<n).map(Double.init), [Double](repeating: 0, count: n), [Double](repeating: 0, count: n)]
        let c = part.clip(from: 1.0, to: 2.2)
        XCTAssertEqual(c.f0.first, 100); XCTAssertEqual(c.f0.last, 220)
        XCTAssertEqual(c.formants?[0].first, 100); XCTAssertEqual(c.formants?[0].count, c.f0.count)
        XCTAssertEqual(c.spans.count, 1)
        XCTAssertEqual(c.spans[0].start, 0.2, accuracy: 1e-12)
    }
}

private extension FormantLane {
    func with(_ f: (inout FormantLane) throws -> Void) rethrows -> FormantLane { var l = self; try f(&l); return l }
    func assign(to x: inout FormantLane) { x = self }
}
