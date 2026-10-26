import XCTest
@testable import IDTAPCore

final class ChikariEditTests: XCTestCase {
    func testInsertNudgeRemoveAndList() throws {
        var p = EditFixtures.sitarPiece()
        // Phrase 1 starts at 3 and already has a chikari at "0.50".
        let key = try p.insertChikari(track: 0, phraseIdx: 1, at: 4.237)
        XCTAssertEqual(key, "1.24")
        var all = p.allDisplayChikaris(track: 0)
        XCTAssertEqual(all.map(\.time), [3.5, 4.24])
        XCTAssertEqual(all.map(\.phraseTimeKey), ["0.50", "1.24"])
        let moved = try p.nudgeChikari(track: 0, phraseIdx: 1, key: key, by: -0.01)
        XCTAssertEqual(moved, "1.23")
        XCTAssertNil(p.phraseGrid[0][1].chikaris["1.24"])
        let id = p.phraseGrid[0][1].chikaris["1.23"]!.uniqueId
        all = p.allDisplayChikaris(track: 0)
        XCTAssertEqual(all.last!.uniqueId, id)
        try p.removeChikari(uniqueId: id)
        XCTAssertEqual(p.allDisplayChikaris(track: 0).count, 1)
        try p.removeChikari(track: 0, phraseIdx: 1, key: "0.50")
        XCTAssertTrue(p.phraseGrid[0][1].chikaris.isEmpty)
        XCTAssertThrowsError(try p.removeChikari(track: 0, phraseIdx: 1, key: "0.50"))
        XCTAssertThrowsError(try p.insertChikari(track: 0, phraseIdx: 7, at: 1))
        assertSettled(p)
    }
}

final class NudgePhraseDivisionTests: XCTestCase {
    func testNudgeRightMovesTheDivisionPastTheFirstTrajectory() throws {
        var p = EditFixtures.sitarPiece()
        p.phraseGrid[0][1].isSectionStart = true
        p.sectionCatGrid[0].append(Piece.initSecCategorization())
        p.adHocSectionCatGrid[0].append(["tag"])
        try p.setSectionChoice(track: 0, sectionIdx: 1, group: "Tala", choice: "Tintal")
        p.settleAfterEdit()
        try p.nudgePhraseDivision(track: 0, phraseIdx: 1, by: 1)
        XCTAssertEqual(p.phraseGrid[0].count, 2)
        XCTAssertEqual(p.phraseGrid[0][1].startTime ?? -1, 4, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0, 7])
        XCTAssertEqual(p.phraseGrid[0][1].trajectories.map(\.id), [0])
        XCTAssertEqual(p.phraseGrid[0][1].isSectionStart, true)
        XCTAssertEqual(p.sectionStarts, [0, 1])
        XCTAssertEqual(p.sectionCatGrid[0][1]["Tala"]?["Tintal"]?.boolValue, true, "section categorisation carried")
        XCTAssertEqual(p.adHocSectionCatGrid[0][1], ["tag"])
        // Chikari at 3.5 s now belongs to phrase 0.
        XCTAssertEqual(p.allDisplayChikaris(track: 0).map(\.phraseIdx), [0])
        assertSettled(p)
    }

    func testNudgeLeftMovesTheDivisionBeforeThePreviousLastTrajectory() throws {
        var p = EditFixtures.sitarPiece()
        try p.nudgePhraseDivision(track: 0, phraseIdx: 1, by: -1)
        XCTAssertEqual(p.phraseGrid[0][1].startTime ?? -1, 1.5, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 12])
        XCTAssertEqual(p.phraseGrid[0][1].trajectories.map(\.id), [0, 7, 0])
        // Moving back restores the layout.
        try p.nudgePhraseDivision(track: 0, phraseIdx: 1, by: 1)
        XCTAssertEqual(p.phraseGrid[0][1].startTime ?? -1, 3, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [1, 12, 0])
        assertSettled(p)
    }

    func testNudgeThatWouldEmptyAPhraseDoesNothing() throws {
        var p = EditFixtures.sitarPiece()
        try p.nudgePhraseDivision(track: 0, phraseIdx: 1, by: 1)   // phrase 1 now has one trajectory
        let before = p
        try p.nudgePhraseDivision(track: 0, phraseIdx: 1, by: 1)
        XCTAssertEqual(p, before)
        XCTAssertThrowsError(try p.nudgePhraseDivision(track: 0, phraseIdx: 0, by: 1))
    }
}

final class RetypeTests: XCTestCase {
    func testRetypeKeepsPitchesAndRederivesShapeDefaults() throws {
        var p = EditFixtures.sitarPiece()
        let bend = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)
        let id = p.trajectory(at: bend)!.uniqueId
        try p.retypeTrajectory(at: bend, to: 7)
        var t = p.trajectory(at: bend)!
        XCTAssertEqual(t.id, 7)
        XCTAssertEqual(t.uniqueId, id)
        XCTAssertEqual(t.pitches.map(\.swara), [0, 4])
        XCTAssertEqual(t.durTot, 1)
        XCTAssertEqual(t.durArray!, [0.2, 0.8], "krintin default")
        XCTAssertEqual(t.articulations["0.2"]?.name, "hammer-on")
        XCTAssertEqual(t.instrumentation, .sitar)
        try p.retypeTrajectory(at: bend, to: 13)
        t = p.trajectory(at: bend)!
        XCTAssertEqual(t.vibObj, VibratoObject())
        XCTAssertEqual(t.durArray!, [1])
        try p.retypeTrajectory(at: bend, to: 12)
        XCTAssertEqual(p.trajectory(at: bend)!.id, 12)
        XCTAssertTrue(p.trajectory(at: bend)!.pitches.isEmpty)
        // …and it merged with the silence that followed the bend.
        XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [12, 0])
        XCTAssertEqual(p.trajectory(at: bend)!.durTot, 1.5, accuracy: 1e-9)
        XCTAssertThrowsError(try p.retypeTrajectory(at: bend, to: 14))
        assertSettled(p)
    }

    func testVibratoAndDampen() throws {
        var p = EditFixtures.sitarPiece()
        let fixedP = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2)
        try p.retypeTrajectory(at: fixedP, to: 13)
        try p.setVibrato(at: fixedP, VibratoObject(rate: 4, extentStart: 0.1, extentEnd: 0.05, vertOffset: 0.01, phase: 0))
        XCTAssertEqual(p.trajectory(at: fixedP)!.vibObj, VibratoObject(rate: 4, extentStart: 0.1, extentEnd: 0.05, vertOffset: 0.01, phase: 0))
        try p.setDampen(at: fixedP, true)
        XCTAssertEqual(p.trajectory(at: fixedP)!.articulations["1.00"]?.name, "dampen")
        try p.setDampen(at: fixedP, false)
        XCTAssertNil(p.trajectory(at: fixedP)!.articulations["1.00"])
        assertSettled(p)
    }
}

final class PhonemeEditTests: XCTestCase {
    private let first = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)
    private let second = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 1)

    func testVowel() throws {
        var p = EditFixtures.vocalPiece()
        try p.setVowel(at: second, "ō")
        let t = p.trajectory(at: second)!
        XCTAssertEqual(t.vowel, "ō")
        XCTAssertEqual(t.vowelHindi, "ओ")
        XCTAssertEqual(t.vowelIpa, "oː")
        XCTAssertEqual(t.vowelEngTrans, "ō")
        XCTAssertThrowsError(try p.setVowel(at: second, "xx"))
        assertSettled(p)
    }

    func testConsonantsAddChangeRemove() throws {
        var p = EditFixtures.vocalPiece()
        // The second trajectory has no start consonant: add, change, remove.
        try p.setStartConsonant(at: second, "gha")
        var t = p.trajectory(at: second)!
        XCTAssertEqual(t.startConsonant, "gha")
        XCTAssertEqual(t.startConsonantHindi, "घ")
        XCTAssertEqual(t.startConsonantIpa, "gʱ")
        XCTAssertEqual(t.startConsonantEngTrans, "gh")
        XCTAssertEqual(t.articulations["0.00"]?.name, "consonant")
        XCTAssertEqual(t.articulations["0.00"]?.hindi, "घ")
        try p.setStartConsonant(at: second, "ṭa")
        t = p.trajectory(at: second)!
        XCTAssertEqual(t.startConsonant, "ṭa")
        XCTAssertEqual(t.articulations["0.00"]?.ipa, "ʈ")
        try p.setStartConsonant(at: second, nil)
        t = p.trajectory(at: second)!
        XCTAssertNil(t.startConsonant)
        XCTAssertNil(t.startConsonantHindi)
        XCTAssertNil(t.articulations["0.00"])
        // The end consonant "ta" exists: change then remove.
        try p.setEndConsonant(at: second, "ma")
        t = p.trajectory(at: second)!
        XCTAssertEqual(t.endConsonant, "ma")
        XCTAssertEqual(t.articulations["1.00"]?.engTrans, "m")
        try p.setEndConsonant(at: second, nil)
        XCTAssertNil(p.trajectory(at: second)!.articulations["1.00"])
        XCTAssertThrowsError(try p.setEndConsonant(at: second, "zz"))
        assertSettled(p)
    }

    func testTablesAreTheReferencesIncludingItsThreeFaults() {
        XCTAssertEqual(Trajectory.cIsos.count, 33)
        // Faithful to trajectory.ts: no retroflex ṇa; 'na' twice (14 dental spelled with n at
        // index 14, n̪ at 19); index 21 'pha' is spelled with the nukta फ़.
        XCTAssertFalse(Trajectory.cIsos.contains("ṇa"))
        XCTAssertEqual(Trajectory.cIsos.indices.filter { Trajectory.cIsos[$0] == "na" }, [14, 19])
        XCTAssertEqual(Trajectory.cHindis[21], "फ़")
        XCTAssertEqual(Trajectory.cIsos.firstIndex(of: "na"), 14, "a 'na' consonant resolves to the first entry")
    }
}

final class SectionEditTests: XCTestCase {
    func testToggleKeepsTheGridsAligned() throws {
        var p = EditFixtures.sitarPiece()
        XCTAssertEqual(p.sectionStarts, [0])
        XCTAssertEqual(p.sectionCatGrid[0].count, 1)
        try p.setSectionStart(track: 0, phraseIdx: 1, true)
        XCTAssertEqual(p.sectionStarts, [0, 1])
        XCTAssertEqual(p.sectionCatGrid[0].count, 2)
        XCTAssertEqual(p.adHocSectionCatGrid[0].count, 2)
        XCTAssertEqual(p.sectionIndex(track: 0, phraseIdx: 1), 1)
        try p.setSectionChoice(track: 0, sectionIdx: 1, group: "Alap", choice: "Jor")
        XCTAssertEqual(p.sectionCatGrid[0][1]["Alap"]?["Jor"]?.boolValue, true)
        XCTAssertEqual(p.sectionCatGrid[0][1]["Alap"]?["Alap"]?.boolValue, false)
        try p.setSectionChoice(track: 0, sectionIdx: 1, group: "Alap", choice: "Alap-Jhala")
        XCTAssertEqual(p.sectionCatGrid[0][1]["Alap"]?["Jor"]?.boolValue, false, "exclusive within the group")
        XCTAssertThrowsError(try p.setSectionChoice(track: 0, sectionIdx: 1, group: "Alap", choice: "Nope"))
        XCTAssertThrowsError(try p.setSectionChoice(track: 0, sectionIdx: 1, group: "Other", choice: "Other"))
        try p.setAdHocSectionField(track: 0, sectionIdx: 1, index: 1, "vistar")
        XCTAssertEqual(p.adHocSectionCatGrid[0][1], ["", "vistar"])
        try p.removeLastAdHocSectionField(track: 0, sectionIdx: 1)
        XCTAssertEqual(p.adHocSectionCatGrid[0][1], [""])
        try p.removeLastAdHocSectionField(track: 0, sectionIdx: 1)
        XCTAssertEqual(p.adHocSectionCatGrid[0][1], [""], "never below one field")
        // An empty field is transient: the loader drops it (the web's constructor does too).
        XCTAssertEqual(Piece.fromJSON(p.toJSON()).adHocSectionCatGrid[0][1], [])
        try p.setAdHocSectionField(track: 0, sectionIdx: 1, index: 0, "gat")
        // Round trip keeps section data; then turn it off.
        assertSettled(p)
        try p.setSectionStart(track: 0, phraseIdx: 1, false)
        XCTAssertEqual(p.sectionStarts, [0])
        XCTAssertEqual(p.sectionCatGrid[0].count, 1)
        XCTAssertEqual(p.adHocSectionCatGrid[0].count, 1)
        XCTAssertThrowsError(try p.setSectionStart(track: 0, phraseIdx: 0, false))
        assertSettled(p)
    }

    func testTopLevelResetsAndFlags() throws {
        var p = EditFixtures.sitarPiece()
        try p.setSectionChoice(track: 0, sectionIdx: 0, group: "Tala", choice: "Rupak")
        try p.setSectionTopLevel(track: 0, sectionIdx: 0, "Improvisation")
        let cat = p.sectionCatGrid[0][0]
        XCTAssertEqual(cat["Top Level"]?.stringValue, "Improvisation")
        XCTAssertEqual(cat["Improvisation"]?["Improvisation"]?.boolValue, true)
        XCTAssertEqual(cat["Tala"]?["Rupak"]?.boolValue, false, "reset")
        try p.setSectionTopLevel(track: 0, sectionIdx: 0, "Composition")
        XCTAssertEqual(p.sectionCatGrid[0][0]["Improvisation"]?["Improvisation"]?.boolValue, false)
        XCTAssertEqual(p.sectionCatGrid[0][0]["Top Level"]?.stringValue, "Composition")
        // The stored top level survives the loader's cleanup.
        let again = Piece.fromJSON(p.toJSON())
        XCTAssertEqual(again.sectionCatGrid[0][0]["Top Level"]?.stringValue, "Composition")
        assertSettled(p)
    }
}
