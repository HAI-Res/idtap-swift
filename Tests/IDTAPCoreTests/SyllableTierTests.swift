import XCTest
@testable import IDTAPCore

/// PROP-8 behaviour beyond the contract fixtures: the tier disabled (preserve, never create),
/// strict round-tripping of what this build does not know, and the editors on a piece that
/// carries the tier (the projection owns the legacy fields there, so every edit goes through
/// the syllables).
final class SyllableTierTests: XCTestCase {

    // MARK: Builders

    static func traj(_ uid: String, vowel: String? = nil, start: String? = nil, end: String? = nil,
                     dur: Double = 0.5) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .number(0), "durTot": .number(dur), "uniqueId": .string(uid),
            "pitches": .array([.object(["swara": .number(0), "raised": .bool(true), "oct": .number(0)])]),
        ]
        if let vowel { o["vowel"] = .string(vowel) }
        if let start { o["startConsonant"] = .string(start) }
        if let end { o["endConsonant"] = .string(end) }
        return .object(o)
    }

    static func silence(_ uid: String, dur: Double = 0.5) -> JSONValue {
        .object(["id": .number(12), "durTot": .number(dur), "uniqueId": .string(uid), "pitches": .array([])])
    }

    static func phrase(_ uid: String, _ trajs: [JSONValue], syllables: JSONValue? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["uniqueId": .string(uid), "trajectoryGrid": .array([.array(trajs), .array([])])]
        if let syllables { o["syllables"] = syllables }
        return .object(o)
    }

    static func piece(_ phrases: [JSONValue], system: JSONValue? = nil, instrument: String = "Vocal (F)") -> JSONValue {
        var o: [String: JSONValue] = ["phraseGrid": .array([.array(phrases)]), "instrumentation": .strings([instrument]),
                                      "title": .string("t")]
        if let system { o["system"] = system }
        return .object(o)
    }

    /// ba-ā ā | ga-ī-la | silence | ī   (one phrase)
    static let melisma: [JSONValue] = [
        traj("t1", vowel: "ā", start: "ba"), traj("t2", vowel: "ā"), traj("t3", vowel: "ā"),
        traj("t4", vowel: "ī", start: "ga", end: "la"), silence("s1"), traj("t5", vowel: "ī"),
    ]

    static let hindustani: JSONValue = .object(["phonology": .string("hindi-urdu")])

    func anchors(_ p: Piece, track: Int = 0) -> [[String]] {
        p.phraseGrid[track].map { ($0.syllables ?? []).map(\.anchorTraj) }
    }

    func syllable(_ p: Piece, _ anchor: String) -> Syllable? {
        p.phraseGrid[0].flatMap { $0.syllables ?? [] }.first { $0.anchorTraj == anchor }
    }

    func vowels(_ p: Piece) -> [String?] { p.phraseGrid[0].flatMap { $0.trajectoryGrid[0].map(\.vowel) } }

    /// After any edit: in-memory legacy fields are the projection, no errors, and a save
    /// reloads to the same tier and the same document.
    func assertTierSettled(_ p: Piece, file: StaticString = #filePath, line: UInt = #line) throws {
        let proj = p.projection()
        for ph in p.phraseGrid[0] where ph.syllables != nil {
            for t in ph.trajectoryGrid[0] {
                XCTAssertEqual(LegacyFields(of: t), proj[t.uniqueId], "\(t.uniqueId) is its projection", file: file, line: line)
            }
        }
        XCTAssertEqual(p.checkSyllableInvariants().errors, [], file: file, line: line)
        let json = p.toJSON()
        let again = Piece.fromJSON(try JSONValue.parse(json.serializedData()))
        XCTAssertEqual(again.toJSON().serialized(), json.serialized(), "save is stable", file: file, line: line)
        XCTAssertEqual(anchors(again), anchors(p), file: file, line: line)
    }

    // MARK: Tier disabled (no system): preserve, never create

    func testFlagOffNeverCreatesSyllables() throws {
        let p = Piece.fromJSON(Self.piece([Self.phrase("p1", Self.melisma)]))
        XCTAssertFalse(p.syllableTierEnabled)
        XCTAssertNil(p.phraseGrid[0][0].syllables, "not persisted")
        XCTAssertEqual(p.effectiveSyllables(track: 0)[0].map(\.anchorTraj), ["t1", "t4", "t5"], "healed for reads")
        XCTAssertNil(p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?.first?["syllables"])

        // A legacy edit stays a legacy edit.
        var q = p
        try q.setVowel(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 1), "i")
        XCTAssertNil(q.phraseGrid[0][0].syllables)
        XCTAssertEqual(vowels(q), ["ā", "i", "ā", "ī", nil, "ī"])
    }

    func testFlagOffKeepsStoredSyllablesExactlyIncludingWhatItDoesNotKnow() throws {
        // A syllable from a later writer: unknown keys at three levels, no `t`, a source this
        // build has never seen, and a value of an unexpected type.
        let stored: JSONValue = .array([
            .object(["anchor": .object(["traj": .string("t1"), "x-future": .bool(true)]),
                     "onset": .string("ba"), "nucleus": .string("ā"),
                     "lyric": .object(["vowel": .string("ā"), "source": .string("pack"), "confidence": .number(0.5)]),
                     "x-stress": .number(2)]),
            .object(["anchor": .object(["traj": .string("t4"), "t": .number(0)]), "onset": .string("ga"),
                     "nucleus": .string("ī"), "coda": .string("la"),
                     "lyric": .object(["vowel": .string("ī"), "source": .string("pack")])]),
            .object(["anchor": .object(["traj": .string("t5"), "t": .number(0)]), "nucleus": .string("ī"),
                     "lyric": .object(["vowel": .string("ī"), "source": .string("pack")])]),
        ])
        let doc = Self.piece([Self.phrase("p1", Self.melisma, syllables: stored), Self.phrase("p2", [Self.traj("u1", vowel: "a")])])
        let p = Piece.fromJSON(doc)
        let out = p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue
        XCTAssertEqual(out?[0]["syllables"], stored, "re-emitted byte-identical")
        XCTAssertNil(out?[1]["syllables"], "the phrase that arrived without the key leaves without it")
        XCTAssertEqual(p.loadReport.legacySafeReasons, ["x-stress"], "an unknown field is not legacy-holdable")
        // And it survives an edit elsewhere in the track.
        var q = p
        try q.setSaFrequency(250)
        XCTAssertEqual(q.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?[0]["syllables"], stored)
    }

    func testMalformedSyllablesValueIsKeptVerbatim() {
        let doc = Self.piece([Self.phrase("p1", Self.melisma, syllables: .string("not a list"))])
        let p = Piece.fromJSON(doc)
        XCTAssertNil(p.phraseGrid[0][0].syllables)
        XCTAssertEqual(p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?.first?["syllables"], .string("not a list"))
    }

    func testUnknownInstrumentationLabelIsWrittenBackAsItCame() {
        let doc = Self.piece([Self.phrase("p1", [Self.traj("t1")])], instrument: "Oud")
        var p = Piece.fromJSON(doc)
        XCTAssertEqual(p.toJSON()["instrumentation"], .strings(["Oud"]), "never rewritten as Sitar")
        p.instrumentation = [.violin]
        XCTAssertEqual(p.toJSON()["instrumentation"], .strings(["Violin"]), "a changed instrument writes its own label")
    }

    func testLyricsTextAndSystemRoundTrip() {
        var doc = Self.piece([Self.phrase("p1", [Self.traj("t1")])],
                             system: .object(["phonology": .string("hindi-urdu"), "x-future": .strings(["a"])]))
        if case .object(var o) = doc { o["lyricsText"] = .array([.string("बाबुल"), .null]); doc = .object(o) }
        let p = Piece.fromJSON(doc)
        XCTAssertEqual(p.lyricsText ?? [], ["बाबुल", nil])
        XCTAssertEqual(p.toJSON()["lyricsText"], doc["lyricsText"])
        XCTAssertEqual(p.toJSON()["system"], doc["system"])
    }

    // MARK: Tier enabled: the heal is persisted

    func testFlagOnPersistsTheHeal() throws {
        let p = Piece.fromJSON(Self.piece([Self.phrase("p1", Self.melisma)], system: Self.hindustani))
        XCTAssertEqual(anchors(p), [["t1", "t4", "t5"]])
        XCTAssertNotNil(p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?.first?["syllables"])
        try assertTierSettled(p)
    }

    // MARK: Editors on a piece that carries the tier

    func loc(_ p: Int, _ i: Int) -> TrajectoryLocation { TrajectoryLocation(track: 0, phraseIdx: p, trajIdx: i) }

    func tierPiece() -> Piece { Piece.fromJSON(Self.piece([Self.phrase("p1", Self.melisma)], system: Self.hindustani)) }

    func testVowelEditMidMelismaCutsTheSyllableAroundIt() throws {
        var p = tierPiece()
        try p.setVowel(at: loc(0, 1), "i")
        XCTAssertEqual(anchors(p), [["t1", "t2", "t3", "t4", "t5"]])
        XCTAssertEqual(vowels(p), ["ā", "i", "ā", "ī", nil, "ī"], "the legacy meaning: only that trajectory changed")
        XCTAssertEqual(syllable(p, "t2")?.lyricSource, "human")
        XCTAssertEqual(syllable(p, "t2")?.nucleus, "i")
        try assertTierSettled(p)
        // Same vowel again: nothing to cut.
        var q = tierPiece()
        try q.setVowel(at: loc(0, 1), "ā")
        XCTAssertEqual(anchors(q), [["t1", "t4", "t5"]])
    }

    func testConsonantEditsStartAndEndSyllables() throws {
        var p = tierPiece()
        try p.setStartConsonant(at: loc(0, 2), "ma")           // mid-melisma onset: a new syllable
        XCTAssertEqual(anchors(p), [["t1", "t3", "t4", "t5"]])
        XCTAssertEqual(syllable(p, "t3")?.onset, .single("ma"))
        try p.setEndConsonant(at: loc(0, 0), "na")             // a coda on t1 ends its syllable there
        XCTAssertEqual(anchors(p), [["t1", "t2", "t3", "t4", "t5"]])
        XCTAssertEqual(syllable(p, "t1")?.coda, .single("na"))
        XCTAssertEqual(syllable(p, "t2")?.nucleus, "ā", "the rest keeps the vowel")
        try p.setEndConsonant(at: loc(0, 3), nil)              // remove la
        XCTAssertNil(syllable(p, "t4")?.coda)
        XCTAssertNil(p.phraseGrid[0][0].trajectoryGrid[0][3].endConsonant)
        try p.setStartConsonant(at: loc(0, 0), nil)            // remove ba
        XCTAssertNil(syllable(p, "t1")?.onset)
        XCTAssertNil(p.phraseGrid[0][0].trajectoryGrid[0][0].articulations["0.00"])
        try assertTierSettled(p)
    }

    func testDeletingAnAnchorDropsItsSyllableAndTheRestKeepsItsVowel() throws {
        var p = tierPiece()
        try p.deleteTrajectory(at: loc(0, 0))
        // t1 is a silence now: its syllable is gone; t2 starts the track after a silence, so it
        // gets a syllable healed from its own fields (as the legacy model would read it).
        XCTAssertEqual(anchors(p), [["t2", "t4", "t5"]])
        XCTAssertEqual(syllable(p, "t2")?.nucleus, "ā")
        XCTAssertNil(syllable(p, "t2")?.onset)
        XCTAssertEqual(vowels(p).compactMap { $0 }, ["ā", "ā", "ī", "ī"])
        try assertTierSettled(p)
    }

    func testRetypingAnAnchorToSilenceDropsItsSyllable() throws {
        var p = tierPiece()
        try p.retypeTrajectory(at: loc(0, 3), to: 12)
        XCTAssertFalse(anchors(p)[0].contains("t4"))
        try assertTierSettled(p)
    }

    func testInsertFixedLeftMovesTheSyllableStartToTheNewTrajectory() throws {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [
            .object(["id": .number(1), "durTot": .number(1), "uniqueId": .string("b1"), "vowel": .string("ā"),
                     "startConsonant": .string("ba"),
                     "pitches": .array([.object(["swara": .number(0), "raised": .bool(true), "oct": .number(0)]),
                                        .object(["swara": .number(1), "raised": .bool(true), "oct": .number(0)])])]),
        ])], system: Self.hindustani))
        try p.insertFixedTrajectoryLeft(at: loc(0, 0), duration: 0.2)
        let row = p.phraseGrid[0][0].trajectoryGrid[0]
        XCTAssertEqual(anchors(p), [[row[0].uniqueId]])
        XCTAssertEqual(row[0].startConsonant, "ba")
        XCTAssertNil(row[1].startConsonant)
        XCTAssertEqual(row.map(\.vowel), ["ā", "ā"])
        try assertTierSettled(p)
    }

    func testSplittingASimpleMultipleKeepsTheAnchor() throws {
        let pitches: JSONValue = .array((0..<3).map { _ in .object(["swara": .number(0), "raised": .bool(true), "oct": .number(0)]) })
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [
            .object(["id": .number(6), "durTot": .number(1), "uniqueId": .string("m1"), "vowel": .string("ā"),
                     "startConsonant": .string("ba"), "endConsonant": .string("la"), "pitches": pitches,
                     "durArray": .numbers([0.5, 0.5])]),
        ])], system: Self.hindustani))
        let ids = try p.splitIntoSeparateBends(at: loc(0, 0))
        XCTAssertEqual(ids.first, "m1")
        XCTAssertEqual(anchors(p), [["m1"]])
        let row = p.phraseGrid[0][0].trajectoryGrid[0]
        XCTAssertEqual(row.first?.startConsonant, "ba")
        XCTAssertEqual(row.last?.endConsonant, "la")
        try assertTierSettled(p)
    }

    func testPasteIntoATierPhraseBringsItsPhonemes() throws {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [
            Self.traj("t1", vowel: "ā", start: "ba"), Self.silence("s1", dur: 2), Self.traj("t2", vowel: "ī"),
        ])], system: Self.hindustani))
        let clip = try p.copyTrajectories(at: [loc(0, 0)])
        let pasted = try p.pasteTrajectories(clip, track: 0, at: 0.75)
        XCTAssertEqual(pasted.count, 1)
        let newUid = p.phraseGrid[0][pasted[0].phraseIdx].trajectoryGrid[0][pasted[0].trajIdx].uniqueId
        XCTAssertEqual(syllable(p, newUid)?.onset, .single("ba"))
        XCTAssertEqual(p.trajectory(at: pasted[0])?.vowel, "ā")
        try assertTierSettled(p)
    }

    func testSplitAndMergeOfATierPhrase() throws {
        var p = tierPiece()
        try p.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.0)   // between t2 and t3, mid-melisma
        XCTAssertEqual(p.phraseGrid[0].count, 2)
        XCTAssertEqual(anchors(p), [["t1"], ["t4", "t5"]])
        XCTAssertEqual(vowels(p), ["ā", "ā", "ā", "ī", nil, "ī"], "the extent crosses the boundary")
        try assertTierSettled(p)
        try p.deletePhraseDivision(track: 0, phraseIdx: 1)
        XCTAssertEqual(anchors(p), [["t1", "t4", "t5"]])
        try assertTierSettled(p)
    }

    /// PROVISIONAL (contract-syllables, 2026-11-13, pending Jon): a phonology this build does
    /// not bundle is never healed and never gains syllables; a stored tier is kept verbatim.
    func testUnbundledPhonologyNeverHealsOrCreates() throws {
        let stored: JSONValue = .array([.object(["anchor": .object(["traj": .string("t1"), "t": .number(0)]),
                                                 "nucleus": .string("q"), "lyric": .object(["vowel": .string("q"), "source": .string("human")])])])
        let system: JSONValue = .object(["phonology": .string("x-unknown")])
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", Self.melisma, syllables: stored),
                                           Self.phrase("p2", [Self.traj("u1", vowel: "a"), Self.silence("s9"), Self.traj("u2", vowel: "a")])],
                                          system: system))
        XCTAssertNil(p.pack)
        XCTAssertTrue(p.syllableTierEnabled)
        XCTAssertNil(p.phraseGrid[0][1].syllables, "not healed on load")
        XCTAssertEqual(p.effectiveSyllables(track: 0)[1], [], "not healed for reads either")
        XCTAssertEqual(p.loadReport.legacySafeReasons, ["pack"])
        try p.deleteTrajectory(at: loc(0, 0))   // drops t1's syllable; nothing is repaired
        try p.insertPhraseDivision(track: 0, phraseIdx: 1, at: (p.phraseGrid[0][1].startTime ?? 0) + 0.75)
        let out = p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue ?? []
        XCTAssertEqual(out[0]["syllables"], .array([]), "the stored tier is kept (its anchor was deleted)")
        XCTAssertTrue(out.dropFirst().allSatisfy { $0["syllables"] == nil }, "no phrase gains the key")
        let again = Piece.fromJSON(Self.piece([Self.phrase("p1", Self.melisma, syllables: stored)], system: system))
        XCTAssertEqual(again.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?.first?["syllables"], stored, "verbatim")
    }

    // MARK: Vocal tracks only (contract PR #8, Jon 2026-11-13)

    func testInstrumentalTrackIsNeverHealedOrProjectedEvenWithTheFlagOn() throws {
        // The editor's default `a` on a sitar, and a stray consonant mirror with no field.
        var t3 = Self.traj("s3", vowel: "a")
        if case .object(var o) = t3 {
            o["articulations"] = .object(["0.00": .object(["name": .string("consonant"), "stroke": .string("ka")])])
            t3 = .object(o)
        }
        let doc = Self.piece([Self.phrase("p1", [Self.traj("s1", vowel: "a"), Self.traj("s2", vowel: "a"), t3])],
                             system: Self.hindustani, instrument: "Sitar")
        var p = Piece.fromJSON(doc)
        XCTAssertNil(p.phraseGrid[0][0].syllables, "no key on a non-vocal track, flag on or off")
        // As stored: the vowels stay, and the consonant mirror with no field is not removed
        // (a projection would clear both). The loader filling in the mirror's display copies
        // is today's normalization, unrelated to the tier.
        let saved = ContractSyllableTests.legacyByUid(p.toJSON())
        XCTAssertEqual(["s1", "s2", "s3"].map { saved[$0]?["vowel"] }, [.string("a"), .string("a"), .string("a")])
        XCTAssertEqual(saved["s3"]?["art0"]?["stroke"], .string("ka"))
        // Legacy editing there is legacy editing: no syllables appear.
        try p.setVowel(at: loc(0, 1), "ā")
        XCTAssertNil(p.phraseGrid[0][0].syllables)
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0][1].vowel, "ā")
        XCTAssertEqual(p.loadReport.errors, [])
    }

    func testAStoredTierOnAnInstrumentalTrackIsKeptWarnedAndNotProjected() throws {
        let stored: JSONValue = .array([.object(["anchor": .object(["traj": .string("s1"), "t": .number(0)]),
                                                 "nucleus": .string("ī"), "lyric": .object(["vowel": .string("ī"), "source": .string("human")])])])
        let doc = Self.piece([Self.phrase("p1", [Self.traj("s1", vowel: "a"), Self.traj("s2", vowel: "a")], syllables: stored)],
                             system: Self.hindustani, instrument: "Sitar")
        var p = Piece.fromJSON(doc)
        XCTAssertEqual(p.loadReport.warnings.map(\.code), ["track-not-vocal"])
        XCTAssertEqual(p.loadReport.legacySafeReasons, ["boundary"], "the heal would not rebuild it")
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0].map(\.vowel), ["a", "a"], "not projected (would be ī)")
        try p.insertPhraseDivision(track: 0, phraseIdx: 0, at: 0.5)
        let out = p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue ?? []
        XCTAssertEqual(out.first?["syllables"], stored, "kept (and re-homed) through an edit")
        XCTAssertEqual(ContractSyllableTests.restricted(ContractSyllableTests.legacyByUid(p.toJSON()), to: ContractSyllableTests.legacyByUid(doc)),
                       ContractSyllableTests.legacyByUid(doc))
    }

    func testTracksBeyondTheInstrumentationAreKeptVerbatim() throws {
        var doc = Self.piece([Self.phrase("p1", Self.melisma)], system: Self.hindustani)
        let extra: JSONValue = .array([Self.phrase("q1", [Self.traj("u1", vowel: "a")])])
        if case .object(var o) = doc {
            o["phraseGrid"] = .array([(o["phraseGrid"]?.arrayValue?.first)!, extra])
            doc = .object(o)
        }
        let p = Piece.fromJSON(doc)
        XCTAssertEqual(p.phraseGrid.count, 1, "not modelled")
        XCTAssertEqual(p.toJSON()["phraseGrid"]?.arrayValue?.last, extra, "but written back as it came, never dropped")
        XCTAssertEqual(p.healedSyllableGrid().last, [nil])
        let again = Piece.fromJSON(try JSONValue.parse(p.toJSON().serializedData()))
        XCTAssertEqual(again, p)
    }

    // MARK: Review of #13 (2026-11-13): regressions

    /// Bug 1: deleting the track's ONLY anchor must not wipe the track's text.
    func testDeletingTheOnlyAnchorKeepsTheRestOfTheText() throws {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [
            Self.traj("t1", vowel: "ā", start: "ba"), Self.traj("t2", vowel: "ā"), Self.traj("t3", vowel: "ā", end: "la"),
        ])], system: Self.hindustani))
        XCTAssertEqual(anchors(p), [["t1"]])
        try p.deleteTrajectory(at: loc(0, 0))
        XCTAssertEqual(anchors(p), [["t2"]], "repaired from the rest of the syllable")
        XCTAssertEqual(syllable(p, "t2")?.nucleus, "ā")
        XCTAssertEqual(syllable(p, "t2")?.coda, .single("la"))
        XCTAssertEqual(vowels(p).compactMap { $0 }, ["ā", "ā"])
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0].last?.endConsonant, "la")
        try assertTierSettled(p)
    }

    /// Bug 1, the other half: on a fresh tier, a drawn trajectory after a silence keeps the
    /// panel's vowel (there were no syllables before the edit, but there is text now).
    func testFirstTextOnAnEmptyTierIsKept() throws {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [Self.silence("s1", dur: 2)])], system: Self.hindustani))
        var o = NewTrajectoryOptions(); o.vowel = "ā"; o.startConsonant = "ba"
        let at = try p.insertTrajectory(track: 0, points: [TrajectoryPoint(time: 0.5, logFreq: 8), TrajectoryPoint(time: 0.9, logFreq: 8)],
                                        id: 0, options: o)
        let uid = p.trajectory(at: at)!.uniqueId
        XCTAssertEqual(anchors(p), [[uid]])
        XCTAssertEqual(p.trajectory(at: at)?.vowel, "ā")
        XCTAssertEqual(p.trajectory(at: at)?.startConsonant, "ba")
        try assertTierSettled(p)
    }

    /// Bug 2: a trajectory drawn snapped onto the end of a sounding one starts its own
    /// syllable when the legacy model would, keeping the panel's phonemes and leaving the
    /// previous coda where it was.
    func testATrajectoryDrawnOntoTheEndOfAnotherKeepsItsOwnPhonemes() throws {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [
            Self.traj("t1", vowel: "ā", start: "ba", end: "la"), Self.silence("s1", dur: 1), Self.traj("t5", vowel: "ī"),
        ])], system: Self.hindustani))
        var o = NewTrajectoryOptions(); o.vowel = "i"; o.startConsonant = "ka"
        let at = try p.insertTrajectory(track: 0, points: [TrajectoryPoint(time: 0.5, logFreq: 8), TrajectoryPoint(time: 0.8, logFreq: 8)],
                                        id: 0, options: o)
        let new = p.trajectory(at: at)!
        XCTAssertEqual(at.trajIdx, 1, "snapped onto the end of t1")
        XCTAssertEqual(syllable(p, new.uniqueId)?.onset, .single("ka"))
        XCTAssertEqual(syllable(p, new.uniqueId)?.nucleus, "i")
        XCTAssertEqual(syllable(p, new.uniqueId)?.lyricSource, "human")
        XCTAssertEqual(new.vowel, "i")
        XCTAssertEqual(new.startConsonant, "ka")
        XCTAssertNil(new.endConsonant, "t1's coda did not move onto it")
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0][0].endConsonant, "la")
        try assertTierSettled(p)
    }

    /// Bug 2, paste: a pasted run with no phonemes after an end consonant starts a syllable
    /// (an empty one) instead of inheriting the previous coda.
    func testPastedRunWithoutPhonemesAfterACodaStartsItsOwnSyllable() throws {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [
            Self.traj("t1", vowel: "ā", start: "ba", end: "la"), Self.silence("s1", dur: 1), Self.traj("t5", vowel: "ī"),
            Self.traj("bare"),
        ])], system: Self.hindustani))
        let clip = try p.copyTrajectories(at: [loc(0, 3)])
        let pasted = try p.pasteTrajectories(clip, track: 0, at: 0.5)
        let uid = p.trajectory(at: pasted[0])!.uniqueId
        XCTAssertNotNil(syllable(p, uid))
        XCTAssertNil(p.trajectory(at: pasted[0])?.endConsonant)
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0][0].endConsonant, "la")
        try assertTierSettled(p)
    }

    static func tieredPiece(_ pack: String, _ syls: [JSONValue], _ trajs: [JSONValue]) -> Piece {
        Piece.fromJSON(piece([phrase("p1", trajs, syllables: .array(syls))], system: .object(["phonology": .string(pack)])))
    }

    static func syl(_ anchor: String, _ fields: [String: JSONValue]) -> JSONValue {
        var o = fields
        o["anchor"] = .object(["traj": .string(anchor), "t": .number(0)])
        return .object(o)
    }

    /// Bug 3a: on packs whose legacy fields are empty by design, the repair continues the
    /// syllable that covered the run, so the piece stays valid.
    func testNonHindiRepairContinuesTheCoveringSyllable() throws {
        let lyric: (String) -> JSONValue = { .object(["vowel": .string($0), "source": .string("human")]) }
        // jyutping sek3 (石) over t1-t3; delete t1.
        var j = Self.tieredPiece("jyutping", [Self.syl("t1", ["onset": .string("s"), "nucleus": .string("e"), "coda": .string("k"),
                                                                "tone": .string("3"), "lyric": lyric("e"), "orthography": .string("石")])],
                                 [Self.traj("t1"), Self.traj("t2"), Self.traj("t3")])
        XCTAssertEqual(j.checkSyllableInvariants().errors, [])
        try j.deleteTrajectory(at: loc(0, 0))
        XCTAssertEqual(anchors(j), [["t2"]])
        XCTAssertEqual(syllable(j, "t2")?.nucleus, "e")
        XCTAssertEqual(syllable(j, "t2")?.coda, .single("k"), "the dropped syllable's coda comes along")
        XCTAssertEqual(syllable(j, "t2")?.tone, "3")
        XCTAssertEqual(j.checkSyllableInvariants().errors, [], "no final-unknown")
        // kurmanji: a silence inserted mid-syllable; the part after it continues the vowel.
        var k = Self.tieredPiece("kurmanji", [Self.syl("t1", ["onset": .string("h"), "nucleus": .string("e"), "coda": .string("r"), "lyric": lyric("e")])],
                                 [Self.traj("t1"), Self.traj("t2"), Self.traj("t3")])
        try k.insertSilentTrajectoryLeft(at: loc(0, 2))
        let t3 = "t3"
        XCTAssertEqual(syllable(k, t3)?.nucleus, "e")
        XCTAssertNil(syllable(k, t3)?.coda, "the original syllable still exists and keeps its coda")
        XCTAssertEqual(k.checkSyllableInvariants().errors, [], "no nucleus-missing")
    }

    /// Bug 3b: syllable-tier codes are warnings, never a save blocker.
    func testSyllableTierCodesDoNotBlockASave() throws {
        let p = Self.tieredPiece("x-unknown", [Self.syl("t1", ["lyric": .object(["vowel": .null, "source": .string("pack")])])],
                                 [Self.traj("t1"), Self.silence("s1"), Self.traj("t2")])
        XCTAssertEqual(p.checkSyllableInvariants().errors.map(\.code), ["unanchored-start"])
        XCTAssertFalse(p.validate().contains { $0.hasPrefix("syllable tier") }, "validate() (the save gate) ignores the tier")
        XCTAssertEqual(p.syllableTierWarnings(), ["syllable tier: unanchored-start"])
    }

    /// Nice-to-have 4: flag off, merging an untiered phrase into a tiered one keeps its text.
    func testFlagOffMergeKeepsTheUntieredPhrasesText() throws {
        let stored: JSONValue = .array([Self.syl("a1", ["onset": .string("ba"), "nucleus": .string("ā"),
                                                         "lyric": .object(["vowel": .string("ā"), "source": .string("pack")])])])
        var p = Piece.fromJSON(Self.piece([Self.phrase("pa", [Self.traj("a1", vowel: "ā", start: "ba")], syllables: stored),
                                           Self.phrase("pb", [Self.traj("b1", vowel: "ī", start: "ga"), Self.traj("b2", vowel: "u")])]))
        XCTAssertFalse(p.syllableTierEnabled)
        try p.deletePhraseDivision(track: 0, phraseIdx: 1)
        let row = p.phraseGrid[0][0].trajectoryGrid[0]
        XCTAssertEqual(row.map(\.vowel), ["ā", "ī", "u"])
        XCTAssertEqual(row.map(\.startConsonant), ["ba", "ga", nil])
        XCTAssertEqual(anchors(p), [["a1", "b1", "b2"]])
    }

    /// Nice-to-have 4: the projection reads STORED syllables only (reference `spans`).
    func testProjectionReadsStoredSyllablesOnly() {
        let stored: JSONValue = .array([Self.syl("a1", ["nucleus": .string("ā"), "lyric": .object(["vowel": .string("ā"), "source": .string("pack")])])])
        let p = Piece.fromJSON(Self.piece([Self.phrase("pu", [Self.traj("u1", vowel: "ī")]),
                                           Self.phrase("ps", [Self.traj("a0", vowel: "ī"), Self.traj("a1", vowel: "ā")], syllables: stored)]))
        // a0 continues nothing stored: the reference projection clears it, whatever pu's in-memory heal says.
        XCTAssertEqual(p.projection()["a0"], LegacyFields())
        XCTAssertEqual(p.projection()["a1"]?.fields["vowel"], "ā")
    }

    /// Nice-to-have 5: a null `syllables` stays null, flag on, through load and edits.
    func testNullSyllablesValueIsNeverOverwritten() throws {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [Self.traj("t1", vowel: "ā")], syllables: .null),
                                           Self.phrase("p2", [Self.traj("t2", vowel: "ī")])], system: Self.hindustani))
        XCTAssertTrue(p.phraseGrid[0][0].hasUnreadableSyllables)
        XCTAssertNil(p.phraseGrid[0][0].syllables)
        try p.setSaFrequency(250)
        try p.deletePhraseDivision(track: 0, phraseIdx: 1)
        let out = p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue ?? []
        XCTAssertEqual(out.first?.objectValue?["syllables"], .null, "the key is still there, still null")
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0].first?.vowel, "ā", "not projected")
    }

    /// Contract 623f520 `syllable-malformed` (reference check_invariants), reported where the
    /// off-limits rule applies; a null `syllables` is absent, not malformed.
    func testSyllableMalformedIsReported() {
        func codes(_ syllables: JSONValue) -> [String] {
            let p = Piece.fromJSON(Self.piece([Self.phrase("p1", [Self.traj("t1", vowel: "ā")], syllables: syllables)],
                                              system: Self.hindustani))
            return p.loadReport.errors.map(\.code)
        }
        let ok = Self.syl("t1", ["nucleus": .string("ā"), "lyric": .object(["vowel": .string("ā"), "source": .string("pack")])])
        // (Every expectation below is the reference's own output for the same piece. A
        // non-empty value counts as "the track has syllables", hence unanchored-start too.)
        XCTAssertEqual(codes(.string("not a list")), ["syllable-malformed", "unanchored-start"], "not a list: once for the phrase")
        XCTAssertEqual(codes(.object(["anchor": .string("t1")])), ["syllable-malformed", "unanchored-start"])
        XCTAssertEqual(codes(.null), [], "null is absent")
        XCTAssertEqual(codes(.array([ok, .number(3)])), ["syllable-malformed"], "a non-object entry; the good one still anchors t1")
        XCTAssertEqual(codes(.array([.object(["anchor": .object(["traj": .string("")]), "lyric": .object(["vowel": .null, "source": .string("pack")])])])),
                       ["syllable-malformed", "unanchored-start"], "an empty anchor.traj")
        XCTAssertEqual(codes(.array([.object(["lyric": .object(["vowel": .null, "source": .string("pack")])])])),
                       ["syllable-malformed", "unanchored-start"], "no anchor")
        XCTAssertEqual(codes(.array([.object(["anchor": .object(["traj": .string("t1"), "t": .number(0)]), "lyric": .null])])),
                       ["syllable-malformed", "unanchored-start"], "a lyric that is not an object")
        XCTAssertEqual(codes(.array([ok])), [], "a well-formed tier reports nothing")
    }

    // MARK: Contract 0.3.1 (PROP-9 data patch)

    func testPackVersionsAndHintsDecode() throws {
        XCTAssertEqual(PhonemePack.named("hindi-urdu")?.packVersion, "1.1.0")
        XCTAssertEqual(PhonemePack.named("jyutping")?.packVersion, "0.2.0")
        XCTAssertEqual(PhonemePack.named("kurmanji")?.packVersion, "0.2.0")
        let j = try XCTUnwrap(PhonemePack.named("jyutping"))
        let tone = try XCTUnwrap(j.hint(.tones, "1"))
        XCTAssertEqual(tone.status, "proposed")
        XCTAssertFalse(tone.isReviewed)
        XCTAssertEqual(tone.example?["romanization"], .string("si1"))
        XCTAssertEqual(tone.checkedExample?["nineTone"], .number(7))
        XCTAssertNotNil(PhonemePack.named("kurmanji")?.hint(.vowels, "e"))
        XCTAssertNil(j.hint(.vowels, "not-a-key"))
    }

    /// Pack keys are NFC (0.3.1); a stored key in another form still resolves, and is written
    /// back as it came.
    func testDecomposedKeysResolveAndRoundTripAsStored() throws {
        let k = try XCTUnwrap(PhonemePack.named("kurmanji"))
        let precomposed = "\u{1E35}", decomposed = "k\u{0331}"   // ḵ
        XCTAssertTrue(k.consonants.keys.contains { $0.unicodeScalars.elementsEqual(precomposed.unicodeScalars) }, "the pack stores NFC")
        XCTAssertNotNil(k.consonants[decomposed], "a decomposed ḵ finds the NFC entry")
        let stored: JSONValue = .array([Self.syl("t1", ["onset": .string(decomposed), "nucleus": .string("e"), "coda": .string("r"),
                                                         "lyric": .object(["vowel": .string("e"), "source": .string("human")])])])
        let p = Self.tieredPiece("kurmanji", stored.arrayValue!, [Self.traj("t1")])
        XCTAssertEqual(p.loadReport.errors, [], "no key-unknown")
        let out = p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?.first?["syllables"]?.arrayValue?.first?["onset"]?.stringValue
        XCTAssertEqual(out.map { Array($0.unicodeScalars) }, Array(decomposed.unicodeScalars), "written back byte for byte")
    }

    func testLegacyEditorsAreOfferedOnlyOnHindiUrduPieces() {
        func piece(_ system: JSONValue?) -> Piece { Piece.fromJSON(Self.piece([Self.phrase("p1", [Self.traj("t1")])], system: system)) }
        XCTAssertTrue(piece(nil).legacyPhonemeEditorsAvailable, "absent system = Hindustani")
        XCTAssertTrue(piece(Self.hindustani).legacyPhonemeEditorsAvailable)
        for id in ["jyutping", "kurmanji", "x-unknown"] {
            var p = piece(.object(["phonology": .string(id)]))
            XCTAssertFalse(p.legacyPhonemeEditorsAvailable, id)
            XCTAssertThrowsError(try p.setVowel(at: loc(0, 0), "ā"), id)
            XCTAssertThrowsError(try p.setStartConsonant(at: loc(0, 0), "ba"), id)
        }
    }

    func testAnotherPacksPhonemesAreNotEditableWithTheHindiEditors() {
        var p = Piece.fromJSON(Self.piece([Self.phrase("p1", [Self.traj("t1")], syllables: .array([]))],
                                          system: .object(["phonology": .string("jyutping")])))
        XCTAssertThrowsError(try p.setVowel(at: loc(0, 0), "ā"))
    }
}
