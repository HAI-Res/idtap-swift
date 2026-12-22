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

    // MARK: The voice's own formants as trajectories

    /// A voice formant: silence, a glide 500→800 Hz, a hold at 800, silence.
    private func voiceF1(_ n: Int = 200) -> [Double] {
        (0..<n).map { k -> Double in
            switch k {
            case 20..<60: return 500 * pow(800.0 / 500, Double(k - 20) / 40)
            case 60..<150: return 800
            default: return 0
            }
        }
    }

    func testTheVoicesFormantIsFittedWithJoinedTrajectories() {
        let v = voiceF1()
        let l = FormantLane([.silence(2)]).filled(withVoice: v)
        XCTAssertEqual(l.duration, 2, accuracy: 1e-9)
        XCTAssertTrue(l.trajectories.first!.isSilent && l.trajectories.last!.isSilent)
        let sung = l.trajectories.filter { !$0.isSilent }
        XCTAssertTrue(sung.allSatisfy(\.fromVoice))
        XCTAssertGreaterThan(sung.count, 1); XCTAssertLessThan(sung.count, 12, "a few trajectories, not one per frame")
        // within the tolerance everywhere it sings, and end to start
        for k in 20..<150 {
            let got = l.value(at: Double(k) / 100) ?? 0
            XCTAssertEqual(log2(got / v[k]), 0, accuracy: log2(1 + FormantFit.tolerance) + 1e-6, "frame \(k)")
        }
        for (a, b) in zip(l.trajectories, l.trajectories.dropFirst()) where !a.isSilent && !b.isSilent {
            XCTAssertEqual(a.hz.last!, b.hz.first!, accuracy: 1e-9)
        }
        XCTAssertEqual(sung.last!.id, 0, "the hold is Fixed")
        // nothing drawn: nothing kept
        XCTAssertEqual(l.drawnOnly().trajectories, [.silence(2)])
    }

    func testEachNoteGetsItsOwnFittedTrajectories() {
        let l = FormantLane([.silence(2)]).filled(withVoice: voiceF1(), breaks: [0.8, 1.1, 1.3])
        let ends = zip(l.starts, l.trajectories).filter { !$0.1.isSilent }.map { $0.0 + $0.1.durTot }
        for b in [0.8, 1.1, 1.3] { XCTAssertTrue(ends.contains { abs($0 - b) < 0.006 }, "a trajectory ends at \(b)") }
        for (a, b) in zip(l.trajectories, l.trajectories.dropFirst()) where !a.isSilent && !b.isSilent {
            XCTAssertEqual(a.hz.last!, b.hz.first!, accuracy: 1e-9)
        }
    }

    func testEditingAFittedTrajectoryDrawsItAndKeepsTheLineJoined() throws {
        var l = FormantLane([.silence(2)]).filled(withVoice: voiceF1())
        let i = try XCTUnwrap(l.trajectories.firstIndex { !$0.isSilent })
        let joint = l.trajectories[i].hz.last!
        l.setHz(at: i, handle: 1, joint * 1.2)
        XCTAssertFalse(l.trajectories[i].fromVoice)
        XCTAssertEqual(l.trajectories[i + 1].hz.first!, joint * 1.2, accuracy: 1e-9, "the next one starts where it ends")
        XCTAssertFalse(l.trajectories[i + 1].fromVoice)
        // kept: the two edited; fitted ones next to them meet them where the voice is anyway, so they stay
        // the voice's own
        let kept = l.drawnOnly(voice: voiceF1())
        XCTAssertEqual(kept.trajectories.filter { !$0.isSilent }.count, 2)
        // filled again, the line still meets the kept ones end to start, and keeping again adds nothing
        let again = kept.filled(withVoice: voiceF1())
        XCTAssertEqual(again.drawnOnly(voice: voiceF1()), kept)
        for (a, b) in zip(again.trajectories, again.trajectories.dropFirst()) where !a.isSilent && !b.isSilent {
            XCTAssertEqual(a.hz.last!, b.hz.first!, accuracy: 1e-9)
        }
    }

    // MARK: F1–F3 share their points' times

    /// Three voice formants that move differently: F1 glides then holds, F2 holds then glides, F3 wobbles.
    private func voice3() -> [[Double]] {
        let f1 = voiceF1()
        let f2 = (0..<200).map { k -> Double in f1[k] == 0 ? 0 : (k < 90 ? 1500 : 1500 * pow(2000.0 / 1500, Double(k - 90) / 60)) }
        let f3 = (0..<200).map { k -> Double in f1[k] == 0 ? 0 : 2600 * (1 + 0.06 * sin(Double(k) / 9)) }
        return [f1, f2, f3]
    }

    private func assertShared(_ ls: [FormantLane], file: StaticString = #filePath, line: UInt = #line) {
        let p = ls.map(\.pointTimes)
        for q in 1..<3 {
            XCTAssertEqual(p[q].count, p[0].count, "F\(q + 1) has as many points as F1", file: file, line: line)
            for (a, b) in zip(p[q], p[0]) { XCTAssertEqual(a, b, accuracy: 2 * FormantLane.sameTime, file: file, line: line) }
        }
    }

    func testTheVoicesThreeFormantsAreFittedAtTheSameTimes() {
        let v = voice3()
        let ls = FormantTrack(lanes: [FormantLane([.silence(2)]), FormantLane([.silence(2)]), FormantLane([.silence(2)])])
            .shown(voice: v, breaks: [1.1])
        assertShared(ls)
        XCTAssertTrue(ls[0].pointTimes.contains { abs($0 - 1.1) < 0.006 }, "cut at the note's boundary")
        for q in 0..<3 {
            for k in 20..<150 {
                let got = ls[q].value(at: Double(k) / 100) ?? 0
                XCTAssertEqual(log2(got / v[q][k]), 0, accuracy: log2(1 + FormantFit.tolerance) + 1e-6, "F\(q + 1) frame \(k)")
            }
            for (a, b) in zip(ls[q].trajectories, ls[q].trajectories.dropFirst()) where !a.isSilent && !b.isSilent {
                XCTAssertEqual(a.hz.last!, b.hz.first!, accuracy: 1e-9)
            }
        }
        XCTAssertTrue(FormantTrack.kept(ls, voice: v, breaks: [1.1]).allSatisfy { $0.trajectories.allSatisfy(\.isSilent) }, "nothing drawn, nothing kept")
    }

    func testADrawnTrajectoryGivesTheOtherLanesItsPoints() {
        let v = voice3()
        let f1 = FormantLane([.silence(0.4), FormantTrajectory(id: 4, hz: [600, 450, 750], durTot: 0.6, durArray: [1.0 / 3, 2.0 / 3]), .silence(1)])
        let ls = FormantTrack(lanes: [f1, FormantLane([.silence(2)]), FormantLane([.silence(2)])]).shown(voice: v)
        assertShared(ls)
        // the Ladle's three points are each lane's points there, and nothing else between
        for q in 1..<3 {
            let inside = ls[q].pointTimes.filter { $0 > 0.4 - 1e-6 && $0 < 1.0 + 1e-6 }
            XCTAssertEqual(inside.count, 3, "F\(q + 1) points in the Ladle's stretch: \(inside)")
            XCTAssertTrue(ls[q].trajectories.allSatisfy { $0.isSilent || $0.fromVoice }, "still the voice's own")
        }
        XCTAssertEqual(ls[0].trajectories.filter { $0.id == 4 }.count, 1, "the Ladle is not cut")
    }

    func testTwoDrawnLanesAreCutAtEachOthersPoints() {
        let f1 = FormantLane([.silence(0.2), FormantTrajectory(id: 1, hz: [500, 800], durTot: 1), .silence(0.8)])
        let f2 = FormantLane([.silence(0.7), FormantTrajectory(id: 0, hz: [1500], durTot: 1), .silence(0.3)])
        let ls = FormantTrack(lanes: [f1, f2, FormantLane([.silence(2)])]).shown(voice: voice3())
        assertShared(ls)
        XCTAssertNotNil(ls[0].handle(at: 0.7), "F1 cut where F2 starts")
        XCTAssertNotNil(ls[1].handle(at: 1.2), "F2 cut where F1 ends")
        XCTAssertEqual(ls[0].value(at: 0.7 - 1e-9)!, f1.value(at: 0.7)!, accuracy: 1e-6, "F1 still passes through its value there")
        // kept again: stable
        let kept = FormantTrack.kept(ls, voice: voice3())
        XCTAssertEqual(FormantTrack.kept(FormantTrack(lanes: kept).shown(voice: voice3()), voice: voice3()), kept)
    }

    func testMovingAPointInTimeMovesItInEveryLane() throws {
        let v = voice3()
        var ls = FormantTrack(lanes: [FormantLane([.silence(2)]), FormantLane([.silence(2)]), FormantLane([.silence(2)])]).shown(voice: v)
        let t = try XCTUnwrap(ls[0].pointTimes.first { $0 > 0.5 && $0 < 1.4 })
        let to = FormantTrack.movePoint(&ls, at: t, to: t + 0.03, edited: 0)
        XCTAssertEqual(to, t + 0.03, accuracy: 1e-9)
        for q in 0..<3 { XCTAssertNotNil(ls[q].handle(at: to), "F\(q + 1) has the point at its new time"); XCTAssertNil(ls[q].handle(at: t)) }
        XCTAssertTrue(ls[0].trajectories.contains { !$0.isSilent && !$0.fromVoice }, "the dragged lane is drawn")
        XCTAssertTrue(ls[1].trajectories.allSatisfy { $0.isSilent || $0.fromVoice }, "the others stay the voice's own")
        // kept: F1's drawn point holds the time for all three
        let kept = FormantTrack.kept(ls, voice: v)
        let again = FormantTrack(lanes: kept).shown(voice: v)
        assertShared(again)
        for q in 0..<3 { XCTAssertNotNil(again[q].handle(at: to)) }
        // no lane's trajectory gets shorter than the shortest
        let far = FormantTrack.movePoint(&ls, at: to, to: to + 5, edited: 0)
        for q in 0..<3 { XCTAssertTrue(ls[q].trajectories.allSatisfy { $0.durTot >= FormantLane.minDuration - 1e-9 || $0.isSilent }, "at \(far)") }
    }

    func testDrawingNextToATrajectoryAttachesToIt() throws {
        var l = FormantLane([.silence(0.5), FormantTrajectory(id: 0, hz: [600], durTot: 0.5), .silence(1)])
        try l.insert(FormantTrajectory(id: 1, hz: [900, 700], durTot: 0.4), at: 1.03, attach: FormantLane.attachTime)
        XCTAssertEqual(l.starts[2], 1.0, accuracy: 1e-9, "its start moved onto the end of the one before")
        XCTAssertEqual(l.trajectories[2].hz, [600, 700])
        XCTAssertThrowsError(try l.insert(FormantTrajectory(id: 0, hz: [600], durTot: 0.2), at: 0.8, attach: 0.05))
    }

    func testCutSlopeAndNudge() throws {
        var l = FormantLane([FormantTrajectory(id: 2, hz: [500, 1000], durTot: 1), .silence(1)])
        let mid = l.value(at: 0.4)!
        XCTAssertEqual(l.cut(at: 0, time: 0.4), 1)
        XCTAssertEqual(l.trajectories.map(\.id), [1, 1, 12])
        XCTAssertEqual(l.trajectories[0].hz.last!, mid, accuracy: 1e-9); XCTAssertEqual(l.trajectories[1].hz.first!, mid, accuracy: 1e-9)
        XCTAssertNil(l.cut(at: 0, time: 0.01), "too short a half")
        var s = FormantLane([FormantTrajectory(id: 2, hz: [500, 1000], durTot: 1)])
        let tr = s.trajectories[0]
        let want = exp2((log2(500.0) + log2(1000)) / 2)
        let slope = try XCTUnwrap(tr.slope(puttingMiddleAt: want))
        s.setSlope(at: 0, slope)
        XCTAssertEqual(s.value(at: 0.5) ?? 0, want, accuracy: 0.5)
        var n = FormantLane([FormantTrajectory(id: 1, hz: [500, 800], durTot: 0.5), FormantTrajectory(id: 1, hz: [800, 600], durTot: 0.5)])
        n.nudge(at: 0, handle: 1, dHz: 1)
        XCTAssertEqual(n.trajectories[0].hz[1], 800 * pow(2, 0.0144), accuracy: 1e-6)
        XCTAssertEqual(n.trajectories[1].hz[0], n.trajectories[0].hz[1], "joined")
        n.nudge(at: 0, handle: 1, dt: 1, big: true)
        XCTAssertEqual(n.starts[1], 0.55, accuracy: 1e-9)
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
        // exactly what is drawn on every drawn frame, and a fade, not a jump, just outside
        XCTAssertEqual(f[0][30], 440, accuracy: 1e-6); XCTAssertEqual(f[0][59], 440, accuracy: 1e-6)
        XCTAssertTrue(f[0][28] < 600 && f[0][28] > 440); XCTAssertTrue(f[0][29] < f[0][28])
        XCTAssertTrue(f[0][61] < 600 && f[0][61] > 440); XCTAssertEqual(f[0][62], 600)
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
