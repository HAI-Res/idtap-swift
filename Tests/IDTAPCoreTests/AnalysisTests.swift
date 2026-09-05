import XCTest
@testable import IDTAPCore

final class FixedPitchDurationTests: XCTestCase {
    private func p(_ s: Int, _ o: Int = 0) -> Pitch { EditFixtures.pitch(s, o) }

    func testPerShape() {
        XCTAssertEqual(Trajectory(id: 0, pitches: [p(0)], durTot: 2).durationsOfFixedPitches(), [String(p(0).numberedPitch): 2])
        XCTAssertEqual(Trajectory(id: 13, pitches: [p(4)], durTot: 1.5).durationsOfFixedPitches(), [String(p(4).numberedPitch): 1.5])
        XCTAssertEqual(Trajectory(id: 1, pitches: [p(0), p(4)], durTot: 2).durationsOfFixedPitches(), [:])
        XCTAssertEqual(Trajectory(id: 1, pitches: [p(0), p(0)], durTot: 2).durationsOfFixedPitches(), [String(p(0).numberedPitch): 2])
        // Ladle: flat first segment.
        let ladle = Trajectory(id: 4, pitches: [p(0), p(0), p(4)], durTot: 3)
        XCTAssertEqual(ladle.durationsOfFixedPitches()[String(p(0).numberedPitch)]!, 1, accuracy: 1e-9)
        // Multi-bend with a repeated neighbour.
        let multi = Trajectory(id: 6, pitches: [p(0), p(2), p(2), p(4)], durTot: 3)
        XCTAssertEqual(multi.durationsOfFixedPitches()[String(p(2).numberedPitch)]!, 1, accuracy: 1e-9)
        // Krintin: each pitch's segment.
        let k = Trajectory(id: 7, pitches: [p(4), p(2)], durTot: 1)
        let kd = k.durationsOfFixedPitches()
        XCTAssertEqual(kd[String(p(4).numberedPitch)]!, 0.2, accuracy: 1e-9)
        XCTAssertEqual(kd[String(p(2).numberedPitch)]!, 0.8, accuracy: 1e-9)
        XCTAssertEqual(Trajectory(id: 12, pitches: [], durTot: 4).durationsOfFixedPitches(), [:])
        // Other spellings.
        XCTAssertEqual(Trajectory(id: 0, pitches: [p(4, 1)], durTot: 1).durationsOfFixedPitches(outputType: .sargamLetter), ["P": 1])
        XCTAssertEqual(Trajectory(id: 0, pitches: [p(4, 1)], durTot: 1).durationsOfFixedPitches(outputType: .chroma), ["7": 1])
        XCTAssertEqual(Trajectory(id: 0, pitches: [p(4, 1)], durTot: 1).durationsOfFixedPitches(outputType: .scaleDegree), ["4": 1])
        XCTAssertEqual(p(4, 1).octavedScaleDegree, "5\u{0307}")
    }

    func testPieceTotalsAndProportions() {
        let piece = EditFixtures.sitarPiece()   // fixed P 1.5 s, krintin P/G 0.2/0.8, fixed S 1 s
        let d = piece.durationsOfFixedPitches()
        XCTAssertEqual(d[String(p(4).numberedPitch)]!, 1.7, accuracy: 1e-9)
        XCTAssertEqual(d[String(p(2).numberedPitch)]!, 0.8, accuracy: 1e-9)
        XCTAssertEqual(d[String(p(0).numberedPitch)]!, 1, accuracy: 1e-9)
        let pr = piece.proportionsOfFixedPitches()
        XCTAssertEqual(pr.values.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(pr[String(p(0).numberedPitch)]!, 1 / 3.5, accuracy: 1e-9)
        // Same chroma in two octaves sums (the reference overwrites).
        let two = [Trajectory(id: 0, pitches: [p(0)], durTot: 1), Trajectory(id: 0, pitches: [p(0, 1)], durTot: 2)]
        XCTAssertEqual(fixedPitchDurations(of: two, outputType: .chroma), ["0": 3])
        XCTAssertEqual(fixedPitchDurations(of: two, countType: .proportional).values.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(piece.allPitchNumbers().count, piece.allPitches().count)
        XCTAssertEqual(piece.allPitchNumbers(repetition: false).first, p(0).numberedPitch)
    }
}

final class PitchTimesTests: XCTestCase {
    private func p(_ s: Int, _ o: Int = 0) -> Pitch { EditFixtures.pitch(s, o) }
    private var sa: Int { p(0).numberedPitch }
    private var ga: Int { p(2).numberedPitch }
    private var pa: Int { p(4).numberedPitch }

    /// sa 1 s (plucked) | bend sa→pa 1 s | silence 0.5 | pa 2 s | silence 6 | ga 1 s
    private func trajs() -> [Trajectory] {
        [Trajectory(id: 0, pitches: [p(0)], durTot: 1),
         Trajectory(id: 1, pitches: [p(0), p(4)], durTot: 1, articulations: [:]),
         Trajectory(id: 12, pitches: [], durTot: 0.5),
         Trajectory(id: 0, pitches: [p(4)], durTot: 2),
         Trajectory(id: 12, pitches: [], durTot: 6),
         Trajectory(id: 0, pitches: [p(2)], durTot: 1)]
    }

    func testPitchTimes() {
        let pts = Analysis.pitchTimes(trajs())
        // The bend's first pitch duplicates sa at 1 s (kept: different time); its last pitch
        // shares the time of the silence so it is dropped.
        XCTAssertEqual(pts.map(\.time), [0, 1, 2, 2.5, 4.5, 10.5])
        XCTAssertEqual(pts.map(\.pitch), [.number(sa), .number(sa), .silence, .number(pa), .silence, .number(ga)])
        XCTAssertEqual(pts.map(\.articulation), [true, false, false, true, false, true])
        let chroma = Analysis.pitchTimes(trajs(), outputType: .chroma)
        XCTAssertEqual(chroma[3].pitch, .number(7))
        XCTAssertEqual(Analysis.pitchTimes(trajs(), outputType: .sargamLetter)[5].pitch, .string("G"))
    }

    func testCondensedDurationsAndOnsets() {
        let cd = Analysis.condensedDurations(trajs())
        // sa runs 0-2, the short silence is absorbed into it; pa 2-4.5 plus 5 s of the long
        // silence; the remaining 1 s of silence is excluded; ga 1 s.
        XCTAssertEqual(cd.map(\.pitch), [.number(sa), .number(pa), .number(ga)])
        XCTAssertEqual(cd.map(\.dur), [2.5, 7, 1])
        let withSilence = Analysis.condensedDurations(trajs(), excludeSilence: false)
        XCTAssertEqual(withSilence.map(\.dur), [2.5, 7, 1, 1])
        let onsets = Analysis.durationsOfPitchOnsets(trajs())
        XCTAssertEqual(onsets, [String(sa): 2.5, String(pa): 7, String(ga): 1])
        let prop = Analysis.durationsOfPitchOnsets(trajs(), countType: .proportional)
        XCTAssertEqual(prop[String(pa)]!, 7 / 10.5, accuracy: 1e-9)
        XCTAssertEqual(prop.values.reduce(0, +), 1, accuracy: 1e-9)
    }

    func testSegmentByDuration() {
        let piece = EditFixtures.sitarPiece()   // 0-1 bend, 1-1.5 sil, 1.5-3 P, 3-4 krintin, 4-5 S
        let segs = Analysis.segmentByDuration(piece, duration: 2)
        XCTAssertEqual(segs.map { $0.map(\.id) }, [[1, 12], [0, 7], [0]])
        XCTAssertEqual(Analysis.segmentByDuration(piece, duration: 2, type: .left).map { $0.count }, [3, 1, 1])
        // The krintin ends exactly on 4 s, which `right` puts in the third bin.
        XCTAssertEqual(Analysis.segmentByDuration(piece, duration: 2, type: .right).map { $0.count }, [2, 1, 2])
        XCTAssertEqual(Analysis.segmentByDuration(piece, duration: 10, removeEmpty: false).count, 1)
    }

    func testPatternCounter() {
        let seq = [0, 2, 4, 0, 2, 4, 0, 2].map { Trajectory(id: 0, pitches: [p($0)], durTot: 1) }
        // As in the reference, the first window only fills the buffer and is never counted, so
        // S G | P S G P S G yields (G,P) (P,S) (S,G) twice each, in first-seen order.
        let patterns = Analysis.patternCounter(seq, size: 2)
        XCTAssertEqual(patterns.map(\.pattern), [[.number(ga), .number(pa)], [.number(pa), .number(sa)], [.number(sa), .number(ga)]])
        XCTAssertEqual(patterns.map(\.count), [2, 2, 2])
        XCTAssertEqual(Analysis.patternCounter(seq, size: 2, targetPitch: .number(pa)).map(\.count), [2])
        XCTAssertEqual(Analysis.patternCounter(seq, size: 2, minSize: 3).count, 0)
        XCTAssertEqual(Analysis.patternCounter(seq, size: 2, minSize: 2).count, 3)
        // A long silence resets the window: two three-pitch runs with a 10 s gap count nothing.
        let broken = seq.prefix(3) + [Trajectory(id: 12, pitches: [], durTot: 10)] + seq.suffix(3)
        XCTAssertEqual(Analysis.patternCounter(Array(broken), size: 3), [])
        // A short silence is absorbed and the run continues.
        let joined = seq.prefix(3) + [Trajectory(id: 12, pitches: [], durTot: 1)] + seq.suffix(3)
        XCTAssertEqual(Analysis.patternCounter(Array(joined), size: 3).map(\.count), [1, 1, 1])
        XCTAssertEqual(Analysis.patternCounter(seq, size: 3, outputType: .sargamLetter).first?.pattern, [.string("G"), .string("P"), .string("S")])
    }

    func testChromaFolding() {
        XCTAssertEqual(Analysis.chromaSeqToCondensedPitchNums([0, 11, 2]), [0, -1, 2])
        XCTAssertEqual(Analysis.chromaSeqToCondensedPitchNums([7, 9, 11, 0, 2]), [-5, -3, -1, 0, 2])
        XCTAssertEqual(Analysis.chromaSeqToCondensedPitchNums([0, 4, 7]), [0, 4, 7])
        XCTAssertEqual(Analysis.argSort([3, 1, 2]), [1, 2, 0])
    }
}

final class QueryTests: XCTestCase {
    private func p(_ s: Int, _ o: Int = 0) -> Pitch { EditFixtures.pitch(s, o) }

    /// Sitar piece: phrase 0 = bend S→P, silence, fixed P (section 0, Alap) ; phrase 1 = krintin P/G, fixed S (section 1, Composition/Tintal),
    /// with the krintin + S grouped.
    private func piece() throws -> Piece {
        var piece = EditFixtures.sitarPiece()
        try piece.setSectionStart(track: 0, phraseIdx: 1, true)
        try piece.setSectionTopLevel(track: 0, sectionIdx: 0, "Alap")
        try piece.setSectionChoice(track: 0, sectionIdx: 0, group: "Alap", choice: "Jor")
        try piece.setSectionTopLevel(track: 0, sectionIdx: 1, "Composition")
        try piece.setSectionChoice(track: 0, sectionIdx: 1, group: "Tala", choice: "Tintal")
        try piece.createGroup(track: 0, phraseIdx: 1, trajIdxs: [0, 1])
        // Phrase 1 labelled Jhala.
        var cat = piece.phraseGrid[0][1].categorizationGrid[0].objectValue!
        var ph = cat["Phrase"]!.objectValue!; ph["Jhala"] = .bool(true); cat["Phrase"] = .object(ph)
        piece.phraseGrid[0][1].categorizationGrid[0] = .object(cat)
        return piece
    }

    private func q(_ configure: (inout QueryOptions) -> Void) -> QueryOptions {
        var o = QueryOptions(); configure(&o); return o
    }

    func testPhraseQueriesByTrajectoryAndPitch() throws {
        let piece = try piece()
        var r = try Query(piece: piece, options: q { $0.category = .trajectoryID; $0.trajectoryID = 7 })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        XCTAssertEqual(r.queryAnswers.map(\.title), ["Phrase 2"])
        XCTAssertEqual(r.queryAnswers[0].startTime, 3, accuracy: 1e-9)
        XCTAssertEqual(r.queryAnswers[0].duration, 2, accuracy: 1e-9)
        r = try Query(piece: piece, options: q { $0.category = .trajectoryID; $0.trajectoryID = 12; $0.designator = .excludes })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .trajectoryID; $0.trajectoryID = 1; $0.designator = .startsWith })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        r = try Query(piece: piece, options: q { $0.category = .trajectoryID; $0.trajectoryID = 0; $0.designator = .endsWith })
        XCTAssertEqual(r.identifiers, [.phrase(0), .phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .pitch; $0.pitch = self.p(2) })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .pitch; $0.pitch = self.p(4); $0.designator = .endsWith })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        XCTAssertEqual(r.stringifiedIdentifiers, ["0"])
        XCTAssertThrowsError(try Query(piece: piece, options: q { $0.category = .pitch }))
        XCTAssertThrowsError(try Query(piece: piece, options: q { $0.category = .vowel; $0.vowel = "a" }), "sitar has no vowels")
    }

    func testSequenceCategories() throws {
        let piece = try piece()
        // Phrase 0 pitches (deduped): S, P; phrase 1: P, G, S.
        var r = try Query(piece: piece, options: q { $0.category = .pitchSequenceStrict; $0.pitchSequence = [self.p(4), self.p(2)] })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .pitchSequenceLoose; $0.pitchSequence = [self.p(0), self.p(4)]; $0.designator = .startsWith })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        r = try Query(piece: piece, options: q { $0.category = .pitchSequenceLoose; $0.pitchSequence = [self.p(4), self.p(0)]; $0.designator = .endsWith })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .trajSequenceStrict; $0.trajIdSequence = [12, 0] })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        r = try Query(piece: piece, options: q { $0.category = .trajSequenceLoose; $0.trajIdSequence = [1, 0]; $0.designator = .excludes })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        XCTAssertEqual(findSequenceIndexes([1, 2], [1, 2, 3, 1, 2]), [0, 3])
        XCTAssertEqual(findSequenceIndexes([9], [1, 2]), [])
        let loose = testLooseSequenceIndexes([1, 3], [1, 2, 3, 4])
        XCTAssertTrue(loose.truth); XCTAssertEqual(loose.firstIdx, 0); XCTAssertEqual(loose.lastIdx, 2)
    }

    func testSectionAndPhraseLabelQueries() throws {
        let piece = try piece()
        var r = try Query(piece: piece, options: q { $0.category = .sectionTopLevel; $0.sectionTopLevel = "Alap" })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        r = try Query(piece: piece, options: q { $0.category = .alapSection; $0.alapSection = "Jor"; $0.designator = .excludes })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .tala; $0.tala = "Tintal" })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .compType; $0.compType = "Dhrupad" })
        XCTAssertEqual(r.identifiers, [])
        r = try Query(piece: piece, options: q { $0.category = .phraseType; $0.phraseType = "Jhala" })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .elaborationType; $0.elaborationType = "Tihai"; $0.designator = .excludes })
        XCTAssertEqual(r.identifiers, [.phrase(0), .phrase(1)])
        XCTAssertThrowsError(try Query(piece: piece, options: q { $0.category = .tala; $0.tala = "Tintal"; $0.designator = .startsWith }))
        XCTAssertThrowsError(try Query(piece: piece, options: q { $0.category = .tala; $0.tala = "Tintal"; $0.segmentation = .sequenceOfTrajectories; $0.sequenceLength = 2 }))
        XCTAssertEqual(r.sectionIndex(ofPhrase: 1), 1)
    }

    func testGroupSequenceAndConnectedSegmentations() throws {
        let piece = try piece()
        let gid = piece.phraseGrid[0][1].groupsGrid[0][0].id
        var r = try Query(piece: piece, options: q { $0.segmentation = .group; $0.category = .trajectoryID; $0.trajectoryID = 7 })
        XCTAssertEqual(r.identifiers, [.group(gid)])
        XCTAssertEqual(r.queryAnswers[0].title, "Phrase 2 Group 0")
        XCTAssertEqual(r.stringifiedIdentifiers, ["\"\(gid)\""])
        r = try Query(piece: piece, options: q { $0.segmentation = .group; $0.category = .tala; $0.tala = "Tintal" })
        XCTAssertEqual(r.identifiers, [.group(gid)])
        // Sequences of two trajectories that include a fixed pitch: (bend,sil) no; (sil,P) yes; (P,krintin) yes; (krintin,S) yes.
        r = try Query(piece: piece, options: q { $0.segmentation = .sequenceOfTrajectories; $0.sequenceLength = 2; $0.category = .trajectoryID; $0.trajectoryID = 0 })
        XCTAssertEqual(r.identifiers, [.trajectory(phraseIdx: 0, trajIdx: 1), .trajectory(phraseIdx: 0, trajIdx: 2), .trajectory(phraseIdx: 1, trajIdx: 0)])
        XCTAssertEqual(r.queryAnswers.map(\.title), ["Phrase 1 Traj 2-3", "Phrase 1 Traj 3 - Phrase 2 Traj 1 ", "Phrase 2 Traj 1-2"])
        XCTAssertEqual(r.stringifiedIdentifiers[0], "{\"phraseIdx\":0,\"trajIdx\":1}")
        XCTAssertThrowsError(try Query(piece: piece, options: q { $0.segmentation = .sequenceOfTrajectories; $0.category = .trajectoryID; $0.trajectoryID = 0 }))
        // Connected: the silence splits the track into [bend] and [P, krintin, S].
        r = try Query(piece: piece, options: q { $0.segmentation = .connectedSequenceOfTrajectories; $0.category = .pitch; $0.pitch = self.p(2) })
        XCTAssertEqual(r.identifiers, [.trajectory(phraseIdx: 0, trajIdx: 2)])
        XCTAssertEqual(r.trajectories[0].map(\.id), [0, 7, 0])
        r = try Query(piece: piece, options: q { $0.segmentation = .connectedSequenceOfTrajectories; $0.category = .trajSequenceLoose; $0.trajIdSequence = [1] })
        XCTAssertEqual(r.identifiers, [.trajectory(phraseIdx: 0, trajIdx: 0)])
    }

    func testDurationBoundsAndMultiple() throws {
        let piece = try piece()
        var r = try Query(piece: piece, options: q { $0.category = .trajectoryID; $0.trajectoryID = 0; $0.maxDur = 2.5 })
        XCTAssertEqual(r.identifiers, [.phrase(1)])
        r = try Query(piece: piece, options: q { $0.category = .trajectoryID; $0.trajectoryID = 0; $0.minDur = 2.5 })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        let a = q { $0.category = .trajectoryID; $0.trajectoryID = 0 }          // both phrases
        let b = q { $0.category = .pitch; $0.pitch = self.p(2) }                 // phrase 1
        let c = q { $0.category = .trajectoryID; $0.trajectoryID = 1 }          // phrase 0
        let every = try Query.multiple(piece: piece, queries: [a, b])
        XCTAssertEqual(every.identifiers, [.phrase(1)])
        XCTAssertEqual(every.answers.map(\.title), ["Phrase 2"])
        let none = try Query.multiple(piece: piece, queries: [b, c])
        XCTAssertEqual(none.identifiers, [])
        let any = try Query.multiple(piece: piece, queries: [b, c], every: false)
        XCTAssertEqual(any.identifiers, [.phrase(0), .phrase(1)], "union sorted by start time")
        // Pairs with a fixed pitch: (sil,P) 2 s, (P,krintin) 2.5 s, (krintin,S) 2 s; maxDur 2 keeps two.
        let seqs = try Query.multiple(piece: piece, queries: [a], segmentation: .sequenceOfTrajectories, sequenceLength: 2, maxDur: 2)
        XCTAssertEqual(seqs.identifiers, [.trajectory(phraseIdx: 0, trajIdx: 1), .trajectory(phraseIdx: 1, trajIdx: 0)])
        XCTAssertThrowsError(try Query.multiple(piece: piece, queries: []))
    }

    func testVocalQueries() throws {
        let piece = EditFixtures.vocalPiece()   // kā S | ā R→G ending ta | silence | i S
        var r = try Query(piece: piece, options: q { $0.category = .vowel; $0.vowel = "i" })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        r = try Query(piece: piece, options: q { $0.category = .startingConsonant; $0.consonant = "ka"; $0.designator = .startsWith })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        r = try Query(piece: piece, options: q { $0.category = .endingConsonant; $0.consonant = "ta"; $0.designator = .endsWith })
        XCTAssertEqual(r.identifiers, [], "consonants have no endsWith in the reference")
        r = try Query(piece: piece, options: q { $0.category = .anyConsonant; $0.consonant = "ta" })
        XCTAssertEqual(r.identifiers, [.phrase(0)])
        r = try Query(piece: piece, options: q { $0.segmentation = .sequenceOfTrajectories; $0.sequenceLength = 1; $0.category = .vowel; $0.vowel = "ā" })
        XCTAssertEqual(r.identifiers.count, 2)
        XCTAssertThrowsError(try Query(piece: piece, options: q { $0.category = .anyConsonant }))
    }
}
