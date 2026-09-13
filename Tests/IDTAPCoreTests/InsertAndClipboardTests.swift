import XCTest
@testable import IDTAPCore

final class InsertTrajectoryFromPointsTests: XCTestCase {
    // Phrase 0 (0-3): bend 0-1 (S→P) | silent 1-1.5 | fixed P 1.5-3.
    private let sa = EditFixtures.pitch(0).logFreq
    private let pa = EditFixtures.pitch(4).logFreq
    private let ga = EditFixtures.pitch(2).logFreq

    func testBendCarvedIntoTheMiddleOfASilence() throws {
        var p = EditFixtures.sitarPiece()
        let loc = try p.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: sa), .init(time: 1.4, logFreq: ga)], id: 1)
        XCTAssertEqual(loc, TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2))
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [1, 12, 1, 12, 0])
        XCTAssertEqual(trajs.map(\.durTot).map { ($0 * 1e9).rounded() / 1e9 }, [1, 0.1, 0.3, 0.1, 1.5])
        let t = trajs[2]
        XCTAssertEqual(t.pitches.map(\.swara), [0, 2])
        XCTAssertEqual(t.durArray!, [1])
        XCTAssertEqual(t.articulations["0.00"]?.strokeNickname, "da")
        XCTAssertEqual(t.slope, 2)
        XCTAssertEqual(p.durTot ?? -1, 5, accuracy: 1e-9)
        assertSettled(p)
    }

    func testEdgesSnapAndPitchesAttachToTheNeighbours() throws {
        var p = EditFixtures.sitarPiece()
        // 1.02 snaps to 1.0 (silence start) and, being at the bend's end near P, takes P exactly;
        // 1.48 snaps to 1.5 and, near the fixed P, takes P too.
        let loc = try p.insertTrajectory(track: 0, points: [.init(time: 1.02, logFreq: pa + 0.02), .init(time: 1.48, logFreq: pa - 0.01)], id: 0)
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [1, 0, 0], "the silence was used up entirely")
        XCTAssertEqual(trajs[1].durTot, 0.5, accuracy: 1e-9)
        XCTAssertEqual(trajs[1].pitches[0].logFreq, pa, accuracy: 1e-12)
        XCTAssertEqual(trajs[1].pitches[0].logOffset, 0, accuracy: 1e-12)
        XCTAssertEqual(loc.trajIdx, 1)
        assertSettled(p)
    }

    func testShapeDefaultsSlopeVibratoAndDampen() throws {
        var p = EditFixtures.sitarPiece()
        var o = NewTrajectoryOptions()
        o.slope = 4
        o.dampen = true
        o.pluck = false
        // Two points for a krintin: the point-derived single segment does not fit, defaults apply.
        try p.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: pa), .init(time: 1.4, logFreq: ga)], id: 7, options: o)
        var t = p.phraseGrid[0][0].trajectories[2]
        XCTAssertEqual(t.id, 7)
        XCTAssertEqual(t.durArray!, [0.2, 0.8])
        XCTAssertNil(t.articulations["0.00"])
        XCTAssertEqual(t.articulations["1.00"]?.name, "dampen")
        XCTAssertEqual(t.articulations["0.2"]?.name, "hammer-off")
        XCTAssertEqual(t.slope, 4)
        // A vibrato with its own parameters.
        var q = EditFixtures.sitarPiece()
        var v = NewTrajectoryOptions()
        v.vibObj = VibratoObject(rate: 3, extentStart: 0.02, extentEnd: 0.02, vertOffset: 0, phase: 0)
        try q.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: sa), .init(time: 1.4, logFreq: sa)], id: 13, options: v)
        t = q.phraseGrid[0][0].trajectories[2]
        XCTAssertEqual(t.vibObj.rate, 3)
        XCTAssertEqual(t.vibObj.phase, 0)
        XCTAssertEqual(t.durArray!, [1])
        // Three points for a multi-bend: the durArray comes from the points.
        var r = EditFixtures.sitarPiece()
        try r.insertTrajectory(track: 0, points: [.init(time: 1.0, logFreq: sa), .init(time: 1.1, logFreq: ga), .init(time: 1.5, logFreq: sa)], id: 6)
        t = r.phraseGrid[0][0].trajectories[1]
        XCTAssertEqual(t.durArray!.map { ($0 * 1e9).rounded() / 1e9 }, [0.2, 0.8])
        assertSettled(p); assertSettled(q); assertSettled(r)
    }

    func testRefusals() {
        var p = EditFixtures.sitarPiece()
        let before = p
        // Inside the bend.
        XCTAssertThrowsError(try p.insertTrajectory(track: 0, points: [.init(time: 0.5, logFreq: sa), .init(time: 1.2, logFreq: sa)], id: 1))
        // Leaves the silence into the fixed P.
        XCTAssertThrowsError(try p.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: sa), .init(time: 2.0, logFreq: sa)], id: 1))
        // Too few / too close / silence shape.
        XCTAssertThrowsError(try p.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: sa)], id: 0))
        XCTAssertThrowsError(try p.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: sa), .init(time: 1.105, logFreq: sa)], id: 0))
        XCTAssertThrowsError(try p.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: sa), .init(time: 1.4, logFreq: sa)], id: 12))
        XCTAssertEqual(p, before)
    }

    func testVocalTrajectoryCarriesPhonemesAndNoPluck() throws {
        var p = EditFixtures.vocalPiece()   // silence 2-2.5
        var o = NewTrajectoryOptions()
        o.vowel = "ū"
        o.startConsonant = "ma"
        o.dampen = true
        o.sargamMagnet = true
        try p.insertTrajectory(track: 0, points: [.init(time: 2.1, logFreq: ga + 0.02), .init(time: 2.4, logFreq: ga + 0.02)], id: 0, options: o)
        let t = p.phraseGrid[0][0].trajectories[3]
        XCTAssertEqual(t.id, 0)
        XCTAssertEqual(t.vowel, "ū")
        XCTAssertEqual(t.vowelHindi, "ऊ")
        XCTAssertEqual(t.startConsonant, "ma")
        XCTAssertEqual(t.articulations["0.00"]?.name, "consonant")
        XCTAssertNil(t.articulations["1.00"], "vocal: no dampen, no pluck")
        XCTAssertEqual(t.pitches[0].logOffset, 0, accuracy: 1e-12, "sargam magnet")
        XCTAssertEqual(t.pitches[0].swara, 2)
        assertSettled(p)
    }
}

final class ClipboardTests: XCTestCase {
    /// Sitar piece with the phrase-0 silence stretched to 3 s (1-4) so a 2 s paste fits.
    private func roomyPiece() -> Piece {
        var p = EditFixtures.sitarPiece()
        p.phraseGrid[0][0].trajectories[1].durTot = 3
        p.settleAfterEdit()
        return p
    }

    func testCopyThenPasteIntoASilence() throws {
        var p = roomyPiece()
        let k = TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0)
        let s = TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 1)
        let gid = try p.createGroup(track: 0, phraseIdx: 1, trajIdxs: [0, 1])
        let clip = try p.copyTrajectories(at: [s, k])   // any order
        XCTAssertEqual(clip.entries.map(\.offset), [0, 1])
        XCTAssertEqual(clip.duration, 2, accuracy: 1e-9)
        XCTAssertEqual(clip.entries.map(\.groupId), [gid, gid])
        let originalIds = clip.entries.map(\.trajectory.uniqueId)
        let pasted = try p.pasteTrajectories(clip, track: 0, at: 1.5)
        XCTAssertEqual(pasted, [TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2), TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 3)])
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [1, 12, 7, 0, 12, 0])
        XCTAssertEqual(trajs.map(\.durTot).map { ($0 * 1e9).rounded() / 1e9 }, [1, 0.5, 1, 1, 0.5, 1.5])
        XCTAssertFalse(originalIds.contains(trajs[2].uniqueId))
        XCTAssertEqual(trajs[2].pitches.map(\.swara), [4, 2])
        XCTAssertEqual(trajs[2].articulations["0.2"]?.name, "hammer-off")
        // The pasted pair is regrouped, under a new group id.
        XCTAssertNotNil(trajs[2].groupId)
        XCTAssertEqual(trajs[2].groupId, trajs[3].groupId)
        XCTAssertNotEqual(trajs[2].groupId, gid)
        XCTAssertEqual(p.phraseGrid[0][0].groupsGrid[0].count, 1)
        // The originals are untouched.
        XCTAssertEqual(p.phraseGrid[0][1].trajectories.map(\.uniqueId), originalIds)
        XCTAssertEqual(p.durTot ?? -1, 7.5, accuracy: 1e-9)
        assertSettled(p)
    }

    func testPasteAtTheEdgesOfTheSilence() throws {
        var p = roomyPiece()
        let clip = try p.copyTrajectories(at: [TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 1)])   // fixed S, 1 s
        try p.pasteTrajectories(clip, track: 0, at: 1.0)   // starts together
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 0, 12, 0])
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[2].durTot, 2, accuracy: 1e-9)
        try p.pasteTrajectories(clip, track: 0, at: 3.0)   // ends together with the remaining silence (2-4)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 0, 12, 0, 0])
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[2].durTot, 1, accuracy: 1e-9)
        try p.pasteTrajectories(clip, track: 0, at: 2.0)   // fills it exactly
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 0, 0, 0, 0])
        assertSettled(p)
    }

    func testPasteRefusesWhereItDoesNotFit() throws {
        var p = EditFixtures.sitarPiece()   // silence is only 0.5 s
        let clip = try p.copyTrajectories(at: [TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0), TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 1)])
        let before = p
        XCTAssertThrowsError(try p.pasteTrajectories(clip, track: 0, at: 1.0))
        XCTAssertThrowsError(try p.pasteTrajectories(clip, track: 0, at: 0.2), "on the bend")
        XCTAssertEqual(p, before)
        XCTAssertEqual(try p.pasteTrajectories(TrajectoryClipboard(entries: [], duration: 0), track: 0, at: 1), [])
    }
}
