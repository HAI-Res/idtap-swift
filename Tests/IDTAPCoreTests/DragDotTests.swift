import XCTest
@testable import IDTAPCore

final class DragDotTests: XCTestCase {

    // Phrase 0 (0-3): bend 0-1 | silent 1-1.5 | fixed P 1.5-3.  Phrase 1 (3-5): krintin 3-4 (dots 3, 3.2, 4) | fixed S 4-5.
    private let bend = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)
    private let fixedP = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2)
    private let krintin = TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0)
    private let fixedS = TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 1)

    func testDotTimes() {
        let p = EditFixtures.sitarPiece()
        XCTAssertEqual(p.dragDotTimes(at: krintin).map { ($0 * 1e9).rounded() / 1e9 }, [3, 3.2, 4])
        XCTAssertEqual(p.dragDotTimes(at: bend), [0, 1])
    }

    func testConstraints() {
        let p = EditFixtures.sitarPiece()
        // Dots on a phrase division are locked.
        XCTAssertEqual(p.constrainDragDotTime(at: krintin, dot: 0, time: 2.5), 3)
        XCTAssertEqual(p.constrainDragDotTime(at: fixedP, dot: 1, time: 4), 3)
        // An inner dot stays minTrajDur inside its neighbours.
        XCTAssertEqual(p.constrainDragDotTime(at: krintin, dot: 1, time: 2), 3.01, accuracy: 1e-9)
        XCTAssertEqual(p.constrainDragDotTime(at: krintin, dot: 1, time: 4.5), 3.99, accuracy: 1e-9)
        // The boundary with a sounding neighbour keeps minTrajDur of it.
        XCTAssertEqual(p.constrainDragDotTime(at: fixedS, dot: 0, time: 3.05), 3.2 + 0.01, accuracy: 1e-9,
                       "no closer than the krintin's last segment start")
        XCTAssertEqual(p.constrainDragDotTime(at: fixedS, dot: 0, time: 4.995), 4.99, accuracy: 1e-9)
        // A silent neighbour can be squeezed to nothing.
        XCTAssertEqual(p.constrainDragDotTime(at: fixedP, dot: 0, time: 0.5), 1.0, accuracy: 1e-9)
        XCTAssertEqual(p.constrainDragDotTime(at: bend, dot: 1, time: 1.4), 1.4, accuracy: 1e-9)
        XCTAssertEqual(p.constrainDragDotTime(at: bend, dot: 1, time: 2), 1.5, accuracy: 1e-9)
    }

    func testInnerDotReshapesDurArrayAndReKeysTheKrintin() throws {
        var p = EditFixtures.sitarPiece()
        let before = p
        try p.moveDragDot(at: krintin, dot: 1, time: 3.5, logFreq: EditFixtures.pitch(2).logFreq)
        let k = p.phraseGrid[0][1].trajectories[0]
        XCTAssertEqual(k.durTot, 1, accuracy: 1e-9)
        XCTAssertEqual(k.durArray!, [0.5, 0.5])
        XCTAssertEqual(k.articulations.keys.sorted(), ["0.00", "0.5"])
        XCTAssertEqual(k.articulations["0.5"]?.name, "hammer-off")
        XCTAssertEqual(k.pitches[1].swara, 2)
        XCTAssertEqual(p.durTot ?? -1, before.durTot ?? -2, accuracy: 1e-9)
        assertSettled(p)
    }

    func testEndDotMovesTheBoundaryWithTheNextTrajectory() throws {
        var p = EditFixtures.sitarPiece()
        try p.moveDragDot(at: krintin, dot: 2, time: 4.3, logFreq: EditFixtures.pitch(2).logFreq)
        let k = p.phraseGrid[0][1].trajectories[0]
        let s = p.phraseGrid[0][1].trajectories[1]
        XCTAssertEqual(k.durTot, 1.3, accuracy: 1e-9)
        XCTAssertEqual(s.durTot, 0.7, accuracy: 1e-9)
        XCTAssertEqual(s.startTime ?? -1, 1.3, accuracy: 1e-9)
        // The first segment kept its length; the last absorbed the change.
        XCTAssertEqual(k.durArray![0] * k.durTot, 0.2, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][1].durTot ?? -1, 2, accuracy: 1e-9)
        assertSettled(p)
    }

    func testStartDotMovesTheBoundaryWithThePreviousTrajectoryAndRequantisesThePitch() throws {
        var p = EditFixtures.sitarPiece()
        // Drag the fixed S's start left to 3.8 and up to G (fixed: both pitches follow).
        try p.moveDragDot(at: fixedS, dot: 0, time: 3.8, logFreq: EditFixtures.pitch(2).logFreq + 0.001)
        let k = p.phraseGrid[0][1].trajectories[0]
        let s = p.phraseGrid[0][1].trajectories[1]
        XCTAssertEqual(k.durTot, 0.8, accuracy: 1e-9)
        XCTAssertEqual(s.durTot, 1.2, accuracy: 1e-9)
        XCTAssertEqual(s.pitches.map(\.swara), [2])
        XCTAssertEqual(s.pitches[0].logOffset, 0.001, accuracy: 1e-9, "quantised through the raga, offset kept")
        assertSettled(p)
    }

    func testStartDotOfAPhraseAbsorbsIntoThePreviousPhraseOnlyWhenNotLocked() throws {
        var p = EditFixtures.sitarPiece()
        // The krintin starts phrase 1: locked, so nothing moves.
        let before = p
        try p.moveDragDot(at: krintin, dot: 0, time: 2.5, logFreq: EditFixtures.pitch(4).logFreq)
        XCTAssertEqual(p.phraseGrid[0][1].startTime ?? -1, 3, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.durTot), before.phraseGrid[0][0].trajectories.map(\.durTot))
        assertSettled(p)
    }

    func testAttachAcrossASilence() throws {
        var p = EditFixtures.sitarPiece()
        // The fixed P starts at 1.5 after a silence that follows the bend (ends 1.0 on P).
        // Dragging its start to 1.03 at P's pitch attaches to the bend's end: the silence closes.
        let pa = EditFixtures.pitch(4).logFreq
        let result = try p.moveDragDot(at: fixedP, dot: 0, time: 1.03, logFreq: pa + 0.01)
        XCTAssertEqual(result.time, 1.0, accuracy: 1e-9)
        XCTAssertEqual(result.logFreq, pa, accuracy: 1e-12)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 0], "the zero-length silence is gone")
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[1].durTot, 2, accuracy: 1e-9)
        assertSettled(p)
        // Far in pitch: no attachment, the silence just shrinks.
        var q = EditFixtures.sitarPiece()
        let r = try q.moveDragDot(at: fixedP, dot: 0, time: 1.03, logFreq: pa + 0.3)
        XCTAssertEqual(r.time, 1.03, accuracy: 1e-9)
        XCTAssertEqual(q.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0])
        XCTAssertEqual(q.phraseGrid[0][0].trajectories[1].durTot, 0.03, accuracy: 1e-9)
        assertSettled(q)
    }

    /// Audit 2026-09-09: an attachment across a silence must never move a dot that is not the
    /// trajectory's real end (the krintin's "last pitch" dot is an inner time dot), nor a dot
    /// that the constraints lock, nor the very first dot of the piece.
    func testAttachmentRespectsInnerDotsLocksAndTheFirstDot() throws {
        let raga = EditFixtures.raga
        let pa = EditFixtures.pitch(4), ga = EditFixtures.pitch(2)
        // Krintin P→G 1 s | silence 20 ms | fixed G 1 s.
        let k = Trajectory(id: 7, pitches: [pa, ga], durTot: 1)
        let sil = Trajectory(id: 12, pitches: [], durTot: 0.02, fundID12: 240)
        let g = Trajectory(id: 0, pitches: [ga], durTot: 1)
        var p = Piece(phrases: [Phrase(trajectories: [k, sil, g], raga: raga)], raga: raga, instrumentation: [.sitar])
        let kLoc = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)
        XCTAssertEqual(p.dragDotTimes(at: kLoc).map { ($0 * 1e6).rounded() / 1e6 }, [0, 0.2, 1])
        // Dot 1 (the G pitch, an inner time dot) released 40 ms before the fixed G at G's pitch:
        // the pitch attaches, the time does not (1.02 would be past the krintin's own end).
        let r = try p.moveDragDot(at: kLoc, dot: 1, time: 0.98, logFreq: ga.logFreq + 0.01)
        XCTAssertEqual(r.time, 0.98, accuracy: 1e-9)
        XCTAssertEqual(r.logFreq, ga.logFreq, accuracy: 1e-12)
        let da = p.phraseGrid[0][0].trajectories[0].durArray!
        XCTAssertEqual(da.map { ($0 * 1e9).rounded() / 1e9 }, [0.98, 0.02])
        XCTAssertTrue(da.allSatisfy { $0 > 0 })
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [7, 12, 0])
        assertSettled(p)
        // Nudging that dot right at the end does not push it past the trajectory either.
        var q = p
        _ = try q.nudgeDragDot(at: kLoc, dot: 1, .right, alted: true)
        XCTAssertTrue(q.phraseGrid[0][0].trajectories[0].durArray!.allSatisfy { $0 > 0 })
        assertSettled(q)

        // A locked division dot: phrase 0 = fixed P 1 s, silence 30 ms; phrase 1 = fixed P 1 s.
        let a = Trajectory(id: 0, pitches: [pa], durTot: 1)
        let s2 = Trajectory(id: 12, pitches: [], durTot: 0.03, fundID12: 240)
        let b = Trajectory(id: 0, pitches: [pa], durTot: 1)
        var m = Piece(phrases: [Phrase(trajectories: [a, s2], raga: raga), Phrase(trajectories: [b], raga: raga)],
                      raga: raga, instrumentation: [.sitar])
        let before = m
        let r2 = try m.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0), dot: 0, time: 1.01, logFreq: pa.logFreq)
        XCTAssertEqual(r2.time, 1.03, accuracy: 1e-9, "the division stays where it was")
        XCTAssertEqual(m.phraseGrid[0][0].trajectories.map(\.durTot), before.phraseGrid[0][0].trajectories.map(\.durTot))
        XCTAssertEqual(m.phraseGrid[0][1].startTime ?? -1, 1.03, accuracy: 1e-9)
        assertSettled(m)

        // The first dot of the piece: the web faults and moves nothing; so do we.
        var f = EditFixtures.sitarPiece()
        let f0 = f
        let r3 = try f.moveDragDot(at: bend, dot: 0, time: 0.3, logFreq: EditFixtures.pitch(0).logFreq)
        XCTAssertEqual(r3.time, 0, accuracy: 1e-9)
        XCTAssertEqual(f.phraseGrid[0][0].trajectories.map(\.durTot), f0.phraseGrid[0][0].trajectories.map(\.durTot))
        XCTAssertEqual(f.durTot ?? -1, 5, accuracy: 1e-9)
    }

    /// A vocal (monophonic) track: neighbours in another phrase do not attract, as the web's
    /// `findPreviousTrajectoryOnSameString` crosses phrases only for sitar and sarangi.
    func testCrossPhraseSnapOnlyForPolyphonicInstruments() throws {
        let raga = EditFixtures.raga
        let pa = EditFixtures.pitch(4), sa = EditFixtures.pitch(0)
        func piece(_ inst: Instrument) -> Piece {
            let a = Trajectory(id: 0, pitches: [pa], durTot: 1, instrumentation: inst)
            let b = Trajectory(id: 0, pitches: [sa], durTot: 1, instrumentation: inst)
            return Piece(phrases: [Phrase(trajectories: [a], raga: raga, instrumentation: [inst.rawValue]),
                                   Phrase(trajectories: [b], raga: raga, instrumentation: [inst.rawValue])],
                         raga: raga, instrumentation: [inst])
        }
        // Dot 1 (the end) of phrase 0's note is locked on the division; only the pitch can snap
        // to the next phrase's first pitch. Sitar: snaps. Vocal: keeps the requested pitch.
        var sitar = piece(.sitar)
        let rs = try sitar.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0), dot: 1, time: 1, logFreq: sa.logFreq + 0.01)
        XCTAssertEqual(rs.logFreq, sa.logFreq, accuracy: 1e-12)
        var vocal = piece(.vocalM)
        let rv = try vocal.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0), dot: 1, time: 1, logFreq: sa.logFreq + 0.01)
        XCTAssertEqual(rv.logFreq, sa.logFreq + 0.01, accuracy: 1e-12)
    }

    func testSargamMagnet() throws {
        var p = EditFixtures.sitarPiece()
        var opts = DragDotOptions()
        opts.sargamMagnetLogFreqs = EditFixtures.raga.getPitches(low: 100, high: 800).map(\.logFreq)
        let r = try p.moveDragDot(at: fixedS, dot: 1, time: 5, logFreq: EditFixtures.pitch(1).logFreq + 0.02, options: opts)
        XCTAssertEqual(r.logFreq, EditFixtures.pitch(1).logFreq, accuracy: 1e-12)
        XCTAssertEqual(p.phraseGrid[0][1].trajectories[1].pitches.map(\.swara), [1])
        assertSettled(p)
    }

    func testNudges() throws {
        var p = EditFixtures.sitarPiece()
        // Right: the krintin's inner dot moves 10 ms (50 with alt).
        var r = try p.nudgeDragDot(at: krintin, dot: 1, .right)
        XCTAssertEqual(r.time, 3.21, accuracy: 1e-9)
        r = try p.nudgeDragDot(at: krintin, dot: 1, .left, alted: true)
        XCTAssertEqual(r.time, 3.16, accuracy: 1e-9)
        // Up: 0.0025 log2 without the magnet, the next scale degree with it.
        let sa = EditFixtures.pitch(0).logFreq
        r = try p.nudgeDragDot(at: fixedS, dot: 0, .up)
        XCTAssertEqual(r.logFreq, sa + 0.0025, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][1].trajectories[1].pitches[0].logOffset, 0.0025, accuracy: 1e-9)
        r = try p.nudgeDragDot(at: fixedS, dot: 0, .up, sargamMagnet: true)
        XCTAssertEqual(r.logFreq, EditFixtures.pitch(1).logFreq, accuracy: 1e-9)
        r = try p.nudgeDragDot(at: fixedS, dot: 0, .down, sargamMagnet: true)
        XCTAssertEqual(r.logFreq, sa, accuracy: 1e-9)
        r = try p.nudgeDragDot(at: fixedS, dot: 0, .down, sargamMagnet: true)
        XCTAssertEqual(r.logFreq, EditFixtures.pitch(6, -1).logFreq, accuracy: 1e-9, "wraps to Ni below")
        assertSettled(p)
        // A pitch outside the raga (komal re in Yaman): up lands on the first degree an octave
        // up, as the web's index −1 does; down faults there and throws here.
        let komalRe = Pitch(swara: 1, oct: 0, raised: false, fundamental: EditFixtures.raga.fundamental, ratios: EditFixtures.raga.stratifiedRatios)
        p.phraseGrid[0][1].trajectoryGrid[0][1].pitches = [komalRe]
        r = try p.nudgeDragDot(at: fixedS, dot: 0, .up, sargamMagnet: true)
        XCTAssertEqual(r.logFreq, EditFixtures.pitch(0, 1).logFreq, accuracy: 1e-9)
        p.phraseGrid[0][1].trajectoryGrid[0][1].pitches = [komalRe]
        XCTAssertThrowsError(try p.nudgeDragDot(at: fixedS, dot: 0, .down, sargamMagnet: true))
    }

    /// With the meter magnet on, a left/right nudge lands on the adjacent corporeal pulse of a
    /// meter the dot lies in (web getAdjacentMeterPulse); without one in reach, the 10 ms step.
    func testMeterMagnetNudgeJumpsToTheAdjacentPulse() throws {
        var p = EditFixtures.sitarPiece()
        // Pulses every 0.25 s from 3.0 to 4.75 (4 × 60/240, 2 repetitions).
        try p.addMeter(Meter(hierarchy: [.count(4)], startTime: 3, tempo: 240, repetitions: 2))
        XCTAssertEqual(p.meters[0].realCorpTimes.prefix(3).map { ($0 * 1e9).rounded() / 1e9 }, [3, 3.25, 3.5])
        var opts = DragDotOptions()
        opts.meterMagnet = true
        var r = try p.nudgeDragDot(at: krintin, dot: 1, .right, options: opts)   // from 3.2
        XCTAssertEqual(r.time, 3.25, accuracy: 1e-9)
        r = try p.nudgeDragDot(at: krintin, dot: 1, .right, options: opts)
        XCTAssertEqual(r.time, 3.5, accuracy: 1e-9)
        r = try p.nudgeDragDot(at: krintin, dot: 1, .left, options: opts)
        XCTAssertEqual(r.time, 3.25, accuracy: 1e-9)
        // Outside every meter the ordinary step applies (the bend's end at 1.0).
        r = try p.nudgeDragDot(at: bend, dot: 1, .right, options: opts)
        XCTAssertEqual(r.time, 1.01, accuracy: 1e-9)
        assertSettled(p)
    }

    func testSlopeNudgeClampsInLogSpace() throws {
        var p = EditFixtures.sitarPiece()
        p.phraseGrid[0][0].trajectories[0] = Trajectory(id: 2, pitches: [EditFixtures.pitch(0), EditFixtures.pitch(4)], durTot: 1)
        p.settleAfterEdit()
        XCTAssertEqual(p.trajectory(at: bend)!.slope, 2)
        try p.nudgeSlope(at: bend, .up)
        XCTAssertEqual(p.trajectory(at: bend)!.slope, pow(2, 1.1), accuracy: 1e-12)
        for _ in 0..<30 { try p.nudgeSlope(at: bend, .right) }
        XCTAssertEqual(p.trajectory(at: bend)!.slope, 8, accuracy: 1e-9)
        for _ in 0..<40 { try p.nudgeSlope(at: bend, .down) }
        XCTAssertEqual(p.trajectory(at: bend)!.slope, 1, accuracy: 1e-9)
        // A bend (id 1) has no slope to nudge.
        try p.nudgeSlope(at: fixedS, .up)
        XCTAssertEqual(p.trajectory(at: fixedS)!.slope, 2)
        assertSettled(p)
    }
}

final class GroupEditTests: XCTestCase {
    func testCreateAndExtendAGroup() throws {
        var p = EditFixtures.sitarPiece()
        let gid = try p.createGroup(track: 0, phraseIdx: 0, trajIdxs: [0, 1])
        XCTAssertEqual(p.phraseGrid[0][0].groupsGrid[0].count, 1)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[0].groupId, gid)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[1].groupId, gid)
        try p.addTrajectory(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2), toGroup: gid)
        let g = p.phraseGrid[0][0].getGroupFromId(gid)!
        XCTAssertEqual(g.trajectoryNums, [0, 1, 2])
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[2].groupId, gid)
        // Survives the wire and reconnects.
        let again = Piece.fromJSON(p.toJSON())
        XCTAssertEqual(again.phraseGrid[0][0].getGroupFromId(gid)?.trajectoryUniqueIds, g.trajectoryUniqueIds)
        assertSettled(p)
    }

    func testAdjacencyIsEnforced() throws {
        var p = EditFixtures.sitarPiece()
        XCTAssertThrowsError(try p.createGroup(track: 0, phraseIdx: 0, trajIdxs: [0, 2])) { XCTAssertEqual($0 as? EditError, .notAdjacent) }
        XCTAssertThrowsError(try p.createGroup(track: 0, phraseIdx: 0, trajIdxs: [0]))
        let gid = try p.createGroup(track: 0, phraseIdx: 1, trajIdxs: [0, 1])
        XCTAssertThrowsError(try p.addTrajectory(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2), toGroup: gid)) {
            XCTAssertEqual($0 as? EditError, .noSuchGroup(gid))
        }
        XCTAssertNil(p.phraseGrid[0][0].trajectories[2].groupId)
    }
}
