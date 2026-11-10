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

    /// The editor's guide line shows `phraseDivisionTime` before the click; it must be exactly
    /// where the click then puts the division.
    func testPredictedDivisionTimeIsWhereTheDivisionLands() throws {
        let base = EditFixtures.sitarPiece()
        for t in stride(from: 0.05, to: 4.96, by: 0.1) {
            var p = base
            let predicted = try XCTUnwrap(p.phraseDivisionTime(track: 0, at: t), "t=\(t)")
            let before = Set(p.phraseGrid[0].map { $0.startTime ?? 0 })
            let pIdx = p.phraseIdxFromTime(t, track: 0)
            try p.insertPhraseDivision(track: 0, phraseIdx: pIdx, at: t)
            let added = p.phraseGrid[0].map { $0.startTime ?? 0 }.filter { s in !before.contains { abs($0 - s) < 1e-9 } }
            // At an existing division nothing new appears; otherwise exactly the predicted one.
            if added.isEmpty { XCTAssertTrue(before.contains { abs($0 - predicted) < 1e-9 }, "t=\(t)") }
            else { XCTAssertEqual(added.first ?? -1, predicted, accuracy: 1e-9, "t=\(t)") }
        }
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

    /// Audit 2026-09-09: a division through a group dissolves it, a group beyond the division
    /// moves to the new phrase with re-based nums, a merge brings the groups along, and a group
    /// whose member is deleted is dropped on settle — so the saved document never carries a
    /// group the web's loader rejects (fewer than two members, or non-adjacent ones).
    func testGroupsSurviveDivisionsOrAreDissolvedCleanly() throws {
        // Through the group: phrase 1's krintin+fixed S grouped; a click near the phrase's end
        // snaps to the group's end = the phrase end, which is not a candidate boundary, so the
        // closest one wins: 4.0, between the two members.
        var p = EditFixtures.sitarPiece()
        try p.createGroup(track: 0, phraseIdx: 1, trajIdxs: [0, 1])
        try p.insertPhraseDivision(track: 0, phraseIdx: 1, at: 4.9)
        XCTAssertEqual(p.phraseGrid[0].map { $0.startTime ?? -1 }, [0, 3, 4])
        XCTAssertTrue(p.phraseGrid[0].allSatisfy { $0.groupsGrid.flatMap { $0 }.isEmpty }, "the cut group is dissolved")
        XCTAssertTrue(p.allTrajectories(track: 0).allSatisfy { $0.groupId == nil })
        XCTAssertEqual(p.validate(), [])
        assertSettled(p)

        // Beyond the division: silence+fixed P grouped, division at 1.0 → the group moves.
        var q = EditFixtures.sitarPiece()
        let gid = try q.createGroup(track: 0, phraseIdx: 0, trajIdxs: [1, 2])
        try q.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.0)
        XCTAssertEqual(q.phraseGrid[0][0].groupsGrid[0].count, 0)
        XCTAssertEqual(q.phraseGrid[0][1].groupsGrid[0].map(\.id), [gid])
        XCTAssertEqual(q.phraseGrid[0][1].groupsGrid[0][0].trajectoryNums, [0, 1])
        XCTAssertEqual(q.phraseGrid[0][1].trajectories.map(\.groupId), [gid, gid])
        XCTAssertEqual(q.phraseGrid[0][1].groupsGrid[0][0].toJSON(resolving: q.phraseGrid[0][1].trajectories)["trajectories"]?.arrayValue?.count, 2)
        XCTAssertEqual(q.validate(), [])
        assertSettled(q)

        // Merge back: the group returns to phrase 0 with its old nums.
        try q.deletePhraseDivision(track: 0, phraseIdx: 1)
        XCTAssertEqual(q.phraseGrid[0][0].groupsGrid[0].map(\.id), [gid])
        XCTAssertEqual(q.phraseGrid[0][0].groupsGrid[0][0].trajectoryNums, [1, 2])
        XCTAssertEqual(q.phraseGrid[0][0].trajectories.map(\.groupId), [nil, gid, gid])
        XCTAssertEqual(q.validate(), [])
        assertSettled(q)

        // Nudging a division through a group dissolves it too (delete + re-insert).
        var n = EditFixtures.sitarPiece()
        try n.createGroup(track: 0, phraseIdx: 1, trajIdxs: [0, 1])
        try n.nudgePhraseDivision(track: 0, phraseIdx: 1, by: 1)
        XCTAssertEqual(n.validate(), [])
        XCTAssertTrue(n.phraseGrid[0].allSatisfy { $0.groupsGrid.flatMap { $0 }.allSatisfy { $0.trajectoryNums.count >= 2 } })
        assertSettled(n)

        // Deleting a member leaves one: the group goes, the survivor's groupId with it.
        var d = EditFixtures.sitarPiece()
        try d.createGroup(track: 0, phraseIdx: 0, trajIdxs: [1, 2])
        try d.deleteTrajectory(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2))
        XCTAssertTrue(d.phraseGrid[0][0].groupsGrid[0].isEmpty)
        XCTAssertTrue(d.phraseGrid[0][0].trajectories.allSatisfy { $0.groupId == nil })
        XCTAssertEqual(d.validate(), [])
        assertSettled(d)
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
