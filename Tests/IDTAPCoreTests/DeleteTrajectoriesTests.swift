import XCTest
@testable import IDTAPCore

final class DeleteTrajectoriesTests: XCTestCase {

    func testDeletedTrajectoryBecomesSilenceAndMergesWithItsNeighbour() throws {
        var p = EditFixtures.sitarPiece()
        let before = p
        // Phrase 0: bend | silent | fixed P. Delete the bend: it joins the silence.
        try p.deleteTrajectory(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0))
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [12, 0])
        XCTAssertEqual(trajs[0].durTot, 1.5, accuracy: 1e-9)
        XCTAssertEqual(trajs[0].fundID12, 240)
        XCTAssertEqual(p.durTot ?? -1, before.durTot ?? -2, accuracy: 1e-9, "duration is preserved")
        XCTAssertEqual(p.phraseGrid[0][1].startTime ?? -1, 3, accuracy: 1e-9)
        assertSettled(p)
        // Undo by value replacement.
        p = before
        XCTAssertEqual(p, before)
    }

    func testDeletingSeveralAtOnceAcrossPhrasesAndStrings() throws {
        var p = EditFixtures.sitarPiece()
        try p.deleteTrajectories(at: [
            TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2),                 // fixed P
            TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0),                 // krintin
            TrajectoryLocation(track: 0, phraseIdx: 1, stringIdx: 1, trajIdx: 0),   // jor
        ])
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 12])
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[1].durTot, 2.0, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][1].trajectories.map(\.id), [12, 0])
        XCTAssertEqual(p.phraseGrid[0][1].trajectoryGrid[1].map(\.id), [12])
        XCTAssertEqual(p.phraseGrid[0][1].trajectoryGrid[1][0].durTot, 2, accuracy: 1e-9)
        XCTAssertEqual(p.durTot ?? -1, 5, accuracy: 1e-9)
        assertSettled(p)
    }

    func testDeletingTheOnlySoundingTrajectoryLeavesASilentPhrase() throws {
        var p = EditFixtures.vocalPiece()
        try p.deleteTrajectories(at: (0..<4).map { TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: $0) })
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [12])
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[0].durTot, 3.5, accuracy: 1e-9)
        XCTAssertTrue(p.phraseGrid[0][0].trajectories[0].articulations.isEmpty, "vocal silence carries no pluck")
        assertSettled(p)
    }

    func testBadLocationChangesNothing() {
        var p = EditFixtures.sitarPiece()
        let before = p
        XCTAssertThrowsError(try p.deleteTrajectories(at: [
            TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0),
            TrajectoryLocation(track: 0, phraseIdx: 9, trajIdx: 0),
        ]))
        XCTAssertEqual(p, before)
    }
}
