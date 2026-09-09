import XCTest
@testable import IDTAPCore

final class RagaEditingTests: XCTestCase {

    func testSaFrequencyMovesEveryPitchLikeTheWeb() throws {
        var p = EditFixtures.sitarPiece()
        let before = p.allPitches().map(\.frequency)
        let ratios = p.allPitches().map(\.ratio)
        try p.setSaFrequency(300)
        XCTAssertEqual(p.raga.fundamental, 300)
        let after = p.allPitches().map(\.frequency)
        // The TS chain sets `pitch.fundamental` and leaves ratio/oct/offset alone: f' = f · 300/240.
        for (i, f) in after.enumerated() { XCTAssertEqual(f, before[i] * 300 / 240, accuracy: 1e-9) }
        XCTAssertEqual(p.allPitches().map(\.ratio), ratios)
        XCTAssertEqual(p.phraseGrid[0][1].raga?.fundamental, 300, "phrases carry the updated raga")
        XCTAssertEqual(p.chikariFreqs[1], 600, accuracy: 1e-9, "drones follow sa")
        XCTAssertThrowsError(try p.setSaFrequency(0))
        // Reload: identical frequencies.
        let again = Piece.fromJSON(p.toJSON())
        XCTAssertEqual(again.allPitches().map(\.frequency), after)
        assertSettled(p)
    }

    func testCentsDeviationEditsOneDegreeAndRoundTrips() throws {
        var p = EditFixtures.sitarPiece()   // Yaman, 7 degrees, 12-TET
        let paIdx = 4
        XCTAssertEqual(p.raga.centsDeviation(at: paIdx)!, 0, accuracy: 1e-9)
        let paBefore = EditFixtures.pitch(4).frequency
        try p.setRagaCentsDeviation(at: paIdx, cents: 3.9)   // just intonation-ish 3/2
        XCTAssertEqual(p.raga.ratios[paIdx], pow(2, 7.0 / 12) * pow(2, 3.9 / 1200), accuracy: 1e-12)
        XCTAssertEqual(p.raga.tuning[4].singleValue, p.raga.ratios[paIdx], accuracy: 1e-12, "tuning mirrors ratios")
        XCTAssertEqual(p.raga.centsDeviation(at: paIdx)!, 3.9, accuracy: 1e-9)
        // Every existing P moved to the new ratio; S did not.
        let pas = p.allPitches().filter { $0.swara == 4 }
        XCTAssertFalse(pas.isEmpty)
        for pa in pas { XCTAssertEqual(pa.frequency, paBefore * pow(2, 3.9 / 1200) * pow(2, Double(pa.oct)), accuracy: 1e-9) }
        XCTAssertEqual(p.allPitches().first { $0.swara == 0 }!.frequency, 240, accuracy: 1e-9)
        XCTAssertEqual(p.chikariFreqs[2], p.raga.fundamental * p.raga.ratios[paIdx] * 2, accuracy: 1e-9, "Pa drone follows")
        // Sargam lines and the Score see it.
        XCTAssertTrue(DisplayDescription.sargamLines(p.raga).contains { $0.label == "P" && abs($0.logFreq - log2(240 * p.raga.ratios[paIdx])) < 1e-9 })
        XCTAssertEqual(ScoreBuilder.tuningTones(p.raga)[paIdx].frequency, 240 * p.raga.ratios[paIdx], accuracy: 1e-9)
        // Reload: ratios, tuning and every frequency identical (PROP-1 keeps ratios on the wire).
        let again = Piece.fromJSON(p.toJSON())
        XCTAssertEqual(again.raga.ratios, p.raga.ratios)
        XCTAssertEqual(again.raga.tuning, p.raga.tuning)
        XCTAssertEqual(again.allPitches().map(\.frequency), p.allPitches().map(\.frequency))
        XCTAssertEqual(again.toJSON().serialized(), p.toJSON().serialized())
        p.resetRagaTunings()
        XCTAssertEqual(p.raga.ratios, p.raga.equalTemperedRatios)
        XCTAssertEqual(p.allPitches().filter { $0.swara == 4 }.first!.frequency, paBefore, accuracy: 1e-9)
        XCTAssertThrowsError(try p.setRagaCentsDeviation(at: 9, cents: 1))
        assertSettled(p)
    }

    func testRuleToggleKeepsRatiosAlignedAndOtherDegreesTuned() throws {
        var p = EditFixtures.sitarPiece()
        try p.setRagaCentsDeviation(at: 4, cents: 3.9)   // detune P first
        let paRatio = p.raga.ratios[4]
        // Add komal re: Yaman gains a degree at index 1; P is now index 5 with the same tuning.
        try p.setRagaRule(swara: 1, lowered: true, present: true)
        XCTAssertTrue(p.raga.hasRule(swara: 1, lowered: true))
        XCTAssertEqual(p.raga.ratios.count, 8)
        XCTAssertEqual(p.raga.ruleSetNumPitches, 8)
        XCTAssertEqual(p.raga.ratios[1], pow(2, 1.0 / 12), accuracy: 1e-12, "the new degree comes from tuning (ET here)")
        XCTAssertEqual(p.raga.ratios[5], paRatio, accuracy: 1e-12, "P kept its detuning")
        XCTAssertEqual(p.raga.sargamLetters, ["S", "r", "R", "G", "M", "P", "D", "N"])
        XCTAssertEqual(p.raga.getPitches(low: 240, high: 479).count, 8)
        // Existing pitches keep their frequencies (realigned to the same ratios).
        XCTAssertEqual(p.allPitches().first { $0.swara == 4 }!.frequency, 240 * paRatio, accuracy: 1e-9)
        // Remove pa: sa/pa are single-valued.
        try p.setRagaRule(swara: 4, present: false)
        XCTAssertFalse(p.raga.hasRule(swara: 4))
        XCTAssertEqual(p.raga.ratios.count, 7)
        XCTAssertNil(p.raga.chikariPitches[2], "no Pa drone without pa")
        // The pitch objects still say swara 4; the stratified ratios still hold pa's tuning.
        XCTAssertEqual(p.allPitches().first { $0.swara == 4 }!.frequency, 240 * paRatio, accuracy: 1e-9)
        XCTAssertThrowsError(try p.setRagaRule(swara: 1, present: true), "re needs a variant")
        XCTAssertThrowsError(try p.setRagaRule(swara: 9, present: true))
        let again = Piece.fromJSON(p.toJSON())
        XCTAssertEqual(again.raga.ruleSet, p.raga.ruleSet)
        XCTAssertEqual(again.allPitches().map(\.frequency), p.allPitches().map(\.frequency))
        assertSettled(p)
    }

    func testSetRatioDirectly() throws {
        var r = Raga(fundamental: 240)
        try r.setRatio(at: 2, 1.25)
        XCTAssertEqual(r.ratios[2], 1.25)
        XCTAssertEqual(r.tuning[2].raised, 1.25)
        XCTAssertEqual(r.tuning[2].lowered, pow(2, 3.0 / 12), accuracy: 1e-12, "the absent variant's tuning is kept")
        XCTAssertEqual(r.stratifiedRatios[2], .pair([pow(2, 3.0 / 12), 1.25]))
        XCTAssertThrowsError(try r.setRatio(at: 7, 1))
    }
}

final class DisplayUpdateTests: XCTestCase {

    private func normalized(_ d: DisplayDescription) -> DisplayDescription {
        var n = d
        n.trajectories.sort { ($0.track, $0.string, $0.phraseIdx, $0.id) < ($1.track, $1.string, $1.phraseIdx, $1.id) }
        n.markers.sort { a, b in
            (a.time, a.layer, "\(a.kind)", a.logFreq ?? 0, a.text ?? "") < (b.time, b.layer, "\(b.kind)", b.logFreq ?? 0, b.text ?? "")
        }
        return n
    }

    func testPhraseAndTrackTagsAreRecorded() {
        let p = EditFixtures.sitarPiece()
        let d = DisplayDescription.build(p)
        XCTAssertEqual(d.phraseStarts, [[0, 3]])
        XCTAssertTrue(d.trajectories.allSatisfy { $0.phraseIdx >= 0 })
        XCTAssertEqual(Set(d.trajectories.map(\.phraseIdx)), [0, 1])
        for m in d.markers {
            switch m.kind {
            case .sargamLabel, .bol, .chikari, .meterPulse: XCTAssertNil(m.phraseIdx, "\(m.kind)")
            default: XCTAssertNotNil(m.phraseIdx, "\(m.kind)")
            }
        }
    }

    func testUpdateAfterALocalEditEqualsAFullRebuild() throws {
        var p = EditFixtures.sitarPiece()
        let d0 = DisplayDescription.build(p)
        // Drag the krintin's inner dot: only phrase 1 changes, no start time moves.
        try p.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0), dot: 1, time: 3.5, logFreq: EditFixtures.pitch(2).logFreq)
        let incremental = DisplayDescription.update(d0, for: p, track: 0, changedPhrases: [1])
        XCTAssertEqual(normalized(incremental), normalized(DisplayDescription.build(p)))
        // An edit that changes a phrase's duration moves the later phrases: they are rebuilt too.
        var q = p
        try q.insertSilentTrajectoryLeft(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0))
        let inc2 = DisplayDescription.update(incremental, for: q, track: 0, changedPhrases: [0])
        XCTAssertEqual(normalized(inc2), normalized(DisplayDescription.build(q)))
        // Inserting a phrase changes the count: the whole track is rebuilt.
        var r = q
        try r.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.6)
        let inc3 = DisplayDescription.update(inc2, for: r, track: 0, changedPhrases: [0])
        XCTAssertEqual(normalized(inc3), normalized(DisplayDescription.build(r)))
        // Coarse form and a raga edit (labels move, polylines do not).
        var s = r
        try s.setRagaCentsDeviation(at: 4, cents: 10)
        let inc4 = DisplayDescription.update(inc3, for: s, changedTracks: [0])
        XCTAssertEqual(normalized(inc4), normalized(DisplayDescription.build(s)))
        // A meter change alone.
        var m = s
        try m.addMeter(Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1))
        let inc5 = DisplayDescription.update(inc4, for: m, track: 0, changedPhrases: [])
        XCTAssertEqual(normalized(inc5), normalized(DisplayDescription.build(m)))
        // A vocal piece exercises the per-phrase vowel labels.
        var v = EditFixtures.vocalPiece()
        let dv = DisplayDescription.build(v)
        try v.setVowel(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 3), "ū")
        XCTAssertEqual(normalized(DisplayDescription.update(dv, for: v, track: 0, changedPhrases: [0])), normalized(DisplayDescription.build(v)))
    }

    /// Structural edits the app reports without a phrase list (or with an incomplete one) must
    /// still leave the incremental result equal to a full rebuild.
    func testUpdateSurvivesStructuralEditsWithAnIncompletePhraseList() throws {
        // Phrase count shrinks: the old last phrase's items must not linger (audit 2026-09-08 #1).
        var p = EditFixtures.sitarPiece()
        try p.insertPhraseDivision(track: 0, phraseIdx: 1, at: 4)   // [0-3][3-4][4-5]
        let d0 = DisplayDescription.build(p)
        XCTAssertEqual(d0.phraseStarts, [[0, 3, 4]])
        try p.deletePhraseDivision(track: 0, phraseIdx: 2)
        let inc = DisplayDescription.update(d0, for: p, track: 0, changedPhrases: [])
        XCTAssertEqual(normalized(inc), normalized(DisplayDescription.build(p)))
        XCTAssertEqual(inc.trajectories.filter { !$0.isSilent }.count, 5)

        // Nudging a division moves a trajectory into the previous phrase, whose start does not move.
        var q = EditFixtures.sitarPiece()
        let dq = DisplayDescription.build(q)
        try q.nudgePhraseDivision(track: 0, phraseIdx: 1, by: 1)
        XCTAssertEqual(q.phraseGrid[0].map { $0.trajectoryGrid[0].count }, [4, 1])
        let incq = DisplayDescription.update(dq, for: q, track: 0, changedPhrases: [1])
        XCTAssertEqual(normalized(incq), normalized(DisplayDescription.build(q)))
        // And back the other way: a trajectory leaves phrase 0 for phrase 1.
        var q2 = q
        try q2.nudgePhraseDivision(track: 0, phraseIdx: 1, by: -1)
        let incq2 = DisplayDescription.update(incq, for: q2, track: 0, changedPhrases: [1])
        XCTAssertEqual(normalized(incq2), normalized(DisplayDescription.build(q2)))

        // A section-start toggle moves nothing; the marker must still appear and disappear.
        var r = EditFixtures.sitarPiece()
        let dr = DisplayDescription.build(r)
        try r.setSectionStart(track: 0, phraseIdx: 1, true)
        let incr = DisplayDescription.update(dr, for: r, track: 0, changedPhrases: [])
        XCTAssertEqual(normalized(incr), normalized(DisplayDescription.build(r)))
        XCTAssertEqual(incr.markers.filter { $0.kind == .sectionStart }.map(\.time), [0, 3])
        try r.setSectionStart(track: 0, phraseIdx: 1, false)
        let incr2 = DisplayDescription.update(incr, for: r, track: 0, changedPhrases: [])
        XCTAssertEqual(normalized(incr2), normalized(DisplayDescription.build(r)))

        // A multi-track delete: the app reports every touched track (DocumentSession.deleteSelection
        // falls back to a full rebuild); the coarse form must match a rebuild for both.
        let one = EditFixtures.sitarPiece()
        var m = Piece(raga: one.raga, instrumentation: [.sitar, .sitar])
        m.phraseGrid = [one.phraseGrid[0], one.phraseGrid[0]]
        m.settleAfterEdit()
        let dm = DisplayDescription.build(m)
        try m.deleteTrajectories(at: [TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0),
                                      TrajectoryLocation(track: 1, phraseIdx: 0, trajIdx: 2)])
        let incm = DisplayDescription.update(dm, for: m, changedTracks: [0, 1])
        XCTAssertEqual(normalized(incm), normalized(DisplayDescription.build(m)))
    }

    func testIncrementalUpdateIsFasterOnALongPiece() throws {
        var p = PerformanceTests.syntheticPiece()
        let full0 = Date()
        let d = DisplayDescription.build(p)
        let fullTime = Date().timeIntervalSince(full0)
        try p.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 200, trajIdx: 1), dot: 1, time: p.dragDotTimes(at: TrajectoryLocation(track: 0, phraseIdx: 200, trajIdx: 1))[1] + 0.02, logFreq: EditFixtures.pitch(2).logFreq)
        let inc0 = Date()
        let u = DisplayDescription.update(d, for: p, track: 0, changedPhrases: [200])
        let incTime = Date().timeIntervalSince(inc0)
        let again0 = Date()
        let rebuilt = DisplayDescription.build(p)
        let rebuildTime = Date().timeIntervalSince(again0)
        print("display: full \(Int(fullTime * 1000)) ms, incremental (1 of 400 phrases) \(Int(incTime * 1000)) ms, rebuild \(Int(rebuildTime * 1000)) ms")
        XCTAssertEqual(normalized(u), normalized(rebuilt))
        XCTAssertLessThan(incTime, rebuildTime, "the incremental update must beat a rebuild")
    }
}
