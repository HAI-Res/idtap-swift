import XCTest
@testable import IDTAPCore

/// Every editing operation on the jor / second string (stringIdx 1), where the web's
/// second-string mode differs from the main string: its own silence, its own neighbours, phrase
/// divisions cutting it, and ensureStringSynchronization keeping it spanning the phrase.
final class SecondStringEditTests: XCTestCase {
    private func p(_ s: Int, _ o: Int = 0) -> Pitch { EditFixtures.pitch(s, o) }

    /// Sitar, two phrases. Main: bend S→P 1 | sil 0.5 | fixed P 1.5 ‖ krintin 1 | fixed S 1.
    /// Second string: phrase 0 = silent 1 | fixed S' 1 | silent 1 ; phrase 1 = fixed S' 2.
    private func piece() -> Piece {
        var base = EditFixtures.sitarPiece()
        base.phraseGrid[0][0].trajectoryGrid[1] = [
            Trajectory(id: 12, pitches: [], durTot: 1, fundID12: 240),
            Trajectory(id: 0, pitches: [p(0, 1)], durTot: 1),
            Trajectory(id: 12, pitches: [], durTot: 1, fundID12: 240),
        ]
        base.settleAfterEdit()
        return base
    }
    private func jor(_ pIdx: Int, _ i: Int) -> TrajectoryLocation { TrajectoryLocation(track: 0, phraseIdx: pIdx, stringIdx: 1, trajIdx: i) }

    func testFixtureSpansThePhrase() {
        let q = piece()
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12, 0, 12])
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.startTime), [0, 1, 2])
        assertSettled(q)
    }

    func testInsertSilentAndFixedOnTheSecondString() throws {
        var q = piece()
        // The fixed S' (1-2) is between silences: silence insert is refused, fixed insert is not (id 0).
        XCTAssertThrowsError(try q.insertSilentTrajectoryLeft(at: jor(0, 1))) { XCTAssertEqual($0 as? EditError, .neighbourAlreadySilent) }
        XCTAssertThrowsError(try q.insertFixedTrajectoryLeft(at: jor(0, 1))) { XCTAssertEqual($0 as? EditError, .fixedTrajectory) }
        // Make it a bend so a fixed insert works, then carve.
        q.phraseGrid[0][0].trajectoryGrid[1][1] = Trajectory(id: 1, pitches: [p(0, 1), p(4, 1)], durTot: 1)
        q.settleAfterEdit()
        try q.insertFixedTrajectoryLeft(at: jor(0, 1))
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12, 0, 1, 12])
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot).map { ($0 * 1e9).rounded() / 1e9 }, [1, 0.1, 0.9, 1])
        XCTAssertEqual(q.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0], "main string untouched")
        XCTAssertEqual(q.phraseGrid[0][0].durTot ?? -1, 3, accuracy: 1e-9)
        // Phrase 1's jor is a single fixed S' spanning it; silence right of it is allowed (next on
        // the string is nothing).
        try q.insertSilentTrajectoryRight(at: jor(1, 0))
        XCTAssertEqual(q.phraseGrid[0][1].trajectoryGrid[1].map(\.id), [0, 12])
        XCTAssertEqual(q.phraseGrid[0][1].trajectoryGrid[1].map(\.durTot), [1.9, 0.1])
        assertSettled(q)
    }

    func testDeleteOnTheSecondStringLeavesTheMainStringAlone() throws {
        var q = piece()
        try q.deleteTrajectory(at: jor(0, 1))
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12], "three silences consolidated")
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1][0].durTot, 3, accuracy: 1e-9)
        XCTAssertEqual(q.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0])
        assertSettled(q)
    }

    func testDragDotsOnTheSecondStringUseSecondStringNeighbours() throws {
        var q = piece()
        // Dot 0 of the fixed S' (at 1.0) moves up to a silent neighbour freely: to 0.5.
        try q.moveDragDot(at: jor(0, 1), dot: 0, time: 0.5, logFreq: p(0, 1).logFreq)
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot).map { ($0 * 1e9).rounded() / 1e9 }, [0.5, 1.5, 1])
        // The last dot of phrase 1's jor is on a phrase division with no next phrase: free until
        // the end; the first dot of phrase 1's jor is locked (division before it).
        let before = q.phraseGrid[0][1].trajectoryGrid[1][0].durTot
        try q.moveDragDot(at: jor(1, 0), dot: 0, time: 2.5, logFreq: p(0, 1).logFreq)
        XCTAssertEqual(q.phraseGrid[0][1].trajectoryGrid[1][0].durTot, before, accuracy: 1e-9, "locked on the division")
        XCTAssertEqual(q.phraseGrid[0][1].startTime ?? -1, 3, accuracy: 1e-9)
        // Nudging an inner-string dot: the jor's dot 1 (end) in phrase 0 with a silent neighbour.
        try q.nudgeDragDot(at: jor(0, 1), dot: 1, .right)
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot).map { ($0 * 1e9).rounded() / 1e9 }, [0.5, 1.51, 0.99])
        assertSettled(q)
    }

    func testInsertTrajectoryIntoTheSecondStringsSilence() throws {
        var q = piece()
        var o = NewTrajectoryOptions()
        o.stringIdx = 1
        // Phrase 0's jor: silence 0-1. Draw a fixed S' from 0.2 to 0.8.
        let loc = try q.insertTrajectory(track: 0, points: [.init(time: 0.2, logFreq: p(0, 1).logFreq), .init(time: 0.8, logFreq: p(0, 1).logFreq)], id: 0, options: o)
        XCTAssertEqual(loc, jor(0, 1))
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12, 0, 12, 0, 12])
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot).map { ($0 * 1e9).rounded() / 1e9 }, [0.2, 0.6, 0.2, 1, 1])
        XCTAssertEqual(q.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0])
        // Inside the main string's silence but on the jor's sounding S': refused.
        XCTAssertThrowsError(try q.insertTrajectory(track: 0, points: [.init(time: 1.2, logFreq: p(0, 1).logFreq), .init(time: 1.4, logFreq: p(0, 1).logFreq)], id: 0, options: o))
        // Without the option the same points go to the main string's silence (1-1.5).
        try q.insertTrajectory(track: 0, points: [.init(time: 1.1, logFreq: p(0).logFreq), .init(time: 1.4, logFreq: p(0).logFreq)], id: 0)
        XCTAssertEqual(q.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0, 12, 0])
        assertSettled(q)
    }

    func testPhraseDivisionCutsTheSecondString() throws {
        var q = piece()
        // Divide phrase 0 at 1.5 (the fixed P's start on the main string): the jor's S' (1-2) is split.
        try q.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.6)
        XCTAssertEqual(q.phraseGrid[0].count, 3)
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12, 0])
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot), [1, 0.5])
        XCTAssertEqual(q.phraseGrid[0][1].trajectoryGrid[1].map(\.id), [0, 12])
        XCTAssertEqual(q.phraseGrid[0][1].trajectoryGrid[1].map(\.durTot), [0.5, 1])
        XCTAssertEqual(q.phraseGrid[0][1].trajectoryGrid[1][0].pitches.map(\.swara), [0])
        // Delete the division: the halves come back together (consolidateContinuousTrajectories).
        try q.deletePhraseDivision(track: 0, phraseIdx: 1)
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12, 0, 12])
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot), [1, 1, 1])
        assertSettled(q)
    }

    func testCopyPasteAndRetypeOnTheSecondString() throws {
        var q = piece()
        let clip = try q.copyTrajectories(at: [jor(0, 1)])   // fixed S' 1 s
        // Paste into phrase 1's jor? It is all sounding: refuse. Into phrase 0's trailing silence (2-3): fits exactly.
        XCTAssertThrowsError(try q.pasteTrajectories(clip, track: 0, at: 3.5, stringIdx: 1))
        let pasted = try q.pasteTrajectories(clip, track: 0, at: 2.0, stringIdx: 1)
        XCTAssertEqual(pasted, [jor(0, 2)])
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12, 0, 0])
        try q.retypeTrajectory(at: jor(0, 2), to: 13)
        XCTAssertEqual(q.phraseGrid[0][0].trajectoryGrid[1][2].id, 13)
        assertSettled(q)
    }
}
