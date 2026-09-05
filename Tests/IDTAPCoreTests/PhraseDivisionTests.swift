import XCTest
@testable import IDTAPCore

final class PhraseDivisionTests: XCTestCase {

    // Phrase 0 (0-3 s): bend 0-1 | silent 1-1.5 | fixed P 1.5-3.  Phrase 1 (3-5 s): krintin 3-4 | fixed S 4-5.

    func testDivisionInsideASoundingTrajectorySnapsToItsNearerEnd() throws {
        var p = EditFixtures.sitarPiece()
        let before = p
        // 1.6 s is inside the fixed P (1.5-3), nearer its start: the division lands on 1.5.
        let newId = try p.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.6)
        XCTAssertEqual(p.phraseGrid[0].count, 3)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 12])
        XCTAssertEqual(p.phraseGrid[0][1].trajectories.map(\.id), [0])
        XCTAssertEqual(p.phraseGrid[0][1].uniqueId, newId)
        XCTAssertEqual(p.phraseGrid[0][1].startTime ?? -1, 1.5, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][1].isSectionStart, false)
        XCTAssertEqual(p.phraseGrid[0][2].startTime ?? -1, 3, accuracy: 1e-9)
        XCTAssertEqual(p.durTot ?? -1, before.durTot ?? -2, accuracy: 1e-9)
        // The second string (silent 3 s) was cut at 1.5 too.
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot), [1.5])
        XCTAssertEqual(p.phraseGrid[0][1].trajectoryGrid[1].map(\.durTot), [1.5])
        assertSettled(p)
    }

    func testDivisionInsideASilenceSplitsItAtTheExactTime() throws {
        var p = EditFixtures.sitarPiece()
        try p.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.2)
        XCTAssertEqual(p.phraseGrid[0].count, 3)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 12])
        XCTAssertEqual(p.phraseGrid[0][0].trajectories[1].durTot, 0.2, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][1].trajectories.map(\.id), [12, 0])
        XCTAssertEqual(p.phraseGrid[0][1].trajectories[0].durTot, 0.3, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][1].startTime ?? -1, 1.2, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[1].map(\.durTot), [1.2])
        XCTAssertEqual(p.phraseGrid[0][1].trajectoryGrid[1].map(\.durTot).reduce(0, +), 1.8, accuracy: 1e-9)
        assertSettled(p)
    }

    func testDivisionMovesLaterChikarisAndSplitsASoundingSecondString() throws {
        var p = EditFixtures.sitarPiece()
        // Phrase 1: chikari at 0.5 (3.5 s absolute); jor S spans 3-5. Divide at 4 (end of krintin).
        try p.insertPhraseDivision(track: 0, phraseIdx: 1, at: 3.9)
        XCTAssertEqual(p.phraseGrid[0].count, 3)
        XCTAssertEqual(p.phraseGrid[0][1].trajectories.map(\.id), [7])
        XCTAssertEqual(p.phraseGrid[0][2].trajectories.map(\.id), [0])
        XCTAssertEqual(p.phraseGrid[0][2].startTime ?? -1, 4, accuracy: 1e-9)
        XCTAssertEqual(Array(p.phraseGrid[0][1].chikaris.keys), ["0.50"], "the chikari stays with phrase 1, key untouched")
        // The jor was split at 4 s: 1 s in each phrase, both sounding sa.
        XCTAssertEqual(p.phraseGrid[0][1].trajectoryGrid[1].map(\.id), [0])
        XCTAssertEqual(p.phraseGrid[0][1].trajectoryGrid[1][0].durTot, 1, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][2].trajectoryGrid[1].map(\.id), [0])
        XCTAssertEqual(p.phraseGrid[0][2].trajectoryGrid[1][0].durTot, 1, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][2].trajectoryGrid[1][0].pitches.map(\.swara), [0])
        // Now a chikari after the cut moves and is re-keyed.
        var q = EditFixtures.sitarPiece()
        q.phraseGrid[0][1].chikaris = ["1.50": Chikari(fundamental: 240)]
        q.settleAfterEdit()
        try q.insertPhraseDivision(track: 0, phraseIdx: 1, at: 3.9)
        XCTAssertTrue(q.phraseGrid[0][1].chikaris.isEmpty)
        XCTAssertEqual(Array(q.phraseGrid[0][2].chikaris.keys), ["0.5"])
        assertSettled(p)
        assertSettled(q)
    }

    func testDeletingADivisionMergesIntoThePreviousPhrase() throws {
        var p = EditFixtures.sitarPiece()
        let before = p
        try p.deletePhraseDivision(track: 0, phraseIdx: 1)
        XCTAssertEqual(p.phraseGrid[0].count, 1)
        let merged = p.phraseGrid[0][0]
        XCTAssertEqual(merged.trajectories.map(\.id), [1, 12, 0, 7, 0])
        XCTAssertEqual(merged.durTot ?? -1, 5, accuracy: 1e-9)
        XCTAssertEqual(Array(merged.chikaris.keys), ["3.50"], "re-keyed by the previous phrase's duration")
        // Second strings concatenate: silent 3 s + jor 2 s.
        XCTAssertEqual(merged.trajectoryGrid[1].map(\.id), [12, 0])
        XCTAssertEqual(p.durTot ?? -1, before.durTot ?? -2, accuracy: 1e-9)
        XCTAssertThrowsError(try p.deletePhraseDivision(track: 0, phraseIdx: 0))
        assertSettled(p)
    }

    func testInsertThenDeleteIsAnIdentityUpToTheSplitSilence() throws {
        var p = EditFixtures.sitarPiece()
        try p.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.6)
        try p.deletePhraseDivision(track: 0, phraseIdx: 1)
        XCTAssertEqual(p.phraseGrid[0].count, 2)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0])
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[1].map(\.id), [12], "the two silences merged back")
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[1][0].durTot, 3, accuracy: 1e-9)
        assertSettled(p)
    }

    func testDeletingASectionStartDropsItsCategorisation() throws {
        var p = EditFixtures.sitarPiece()
        p.phraseGrid[0][1].isSectionStart = true
        p.sectionCatGrid[0].append(Piece.initSecCategorization())
        p.adHocSectionCatGrid[0].append(["x"])
        XCTAssertEqual(p.sectionStarts, [0, 1])
        try p.deletePhraseDivision(track: 0, phraseIdx: 1)
        XCTAssertEqual(p.sectionStarts, [0])
        XCTAssertEqual(p.sectionCatGrid[0].count, 1)
        XCTAssertEqual(p.adHocSectionCatGrid[0].count, 1)
        assertSettled(p)
    }

    func testContinuousFixedTrajectoriesMergeOnTheSecondString() {
        let sa = EditFixtures.pitch(0)
        var phrase = Phrase(raga: EditFixtures.raga, trajectoryGrid: [
            [Trajectory(id: 0, pitches: [sa], durTot: 3)],
            [Trajectory(id: 0, pitches: [sa], durTot: 1),
             Trajectory(id: 0, pitches: [sa], durTot: 1, articulations: [:]),
             Trajectory(id: 0, pitches: [sa], durTot: 1)],   // default pluck: not merged
        ])
        phrase.consolidateContinuousTrajectories()
        XCTAssertEqual(phrase.trajectoryGrid[1].map(\.durTot), [2, 1])
    }
}
