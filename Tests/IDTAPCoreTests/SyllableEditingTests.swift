import XCTest
@testable import IDTAPCore

/// The syllable editor's model: typed text -> keys for the three packs, and the operations of
/// the web's lyric mode (create over a run, change parts, move a start, merge).
final class SyllableEditingTests: XCTestCase {

    typealias T = SyllableTierTests

    /// t1 t2 t3 | silence | t4 t5, one phrase, an empty tier.
    static func notes() -> [JSONValue] {
        [T.traj("t1"), T.traj("t2"), T.traj("t3"), T.silence("s1"), T.traj("t4"), T.traj("t5")]
    }

    /// The tier starts with one syllable, on the note after the silence (a start the tier
    /// requires), so the edits under test are the only thing that changes it.
    func piece(_ pack: String) -> Piece {
        let vowel = pack == "jyutping" ? "aa" : "a"
        let filler = T.syl("t4", ["nucleus": .string(vowel), "lyric": .object(["vowel": .string(vowel), "source": .string("pack")])])
        return T.tieredPiece(pack, [filler], Self.notes())
    }

    func anchors(_ p: Piece) -> [String] { p.phraseGrid[0].flatMap { ($0.syllables ?? []).map(\.anchorTraj) } }

    func one(_ pack: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> SyllableParts {
        let parsed = try XCTUnwrap(PhonemePack.named(pack)).parseSyllableText(text)
        XCTAssertEqual(parsed.count, 1, "one syllable", file: file, line: line)
        XCTAssertEqual(parsed.first?.errors, [], file: file, line: line)
        return try XCTUnwrap(parsed.first).parts
    }

    func settled(_ p: Piece, allowing: Set<String> = [], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(p.checkSyllableInvariants().errors.filter { !allowing.contains($0.code) }, [], file: file, line: line)
        let json = p.toJSON()
        let again = Piece.fromJSON(try JSONValue.parse(json.serializedData()))
        XCTAssertEqual(again.toJSON().serialized(), json.serialized(), "save is stable", file: file, line: line)
    }

    // MARK: Pack order

    func testTablesKeepThePacksOrder() throws {
        let k = try XCTUnwrap(PhonemePack.named("kurmanji"))
        XCTAssertEqual(Array(k.orderedKeys(.consonants).prefix(4)), ["b", "c", "ç", "ç̱"])
        XCTAssertEqual(k.orderedKeys(.consonants).count, 31)
        XCTAssertEqual(k.orderedKeys(.codas), k.orderedKeys(.consonants), "codas are the consonants")
        XCTAssertEqual(k.orderedKeys(.vowels), ["î", "i", "ê", "e", "û", "u", "o", "a"])
        let h = try XCTUnwrap(PhonemePack.named("hindi-urdu"))
        XCTAssertEqual(Array(h.orderedKeys(.consonants).prefix(5)), ["ka", "kha", "ga", "gha", "ṅa"])
        let j = try XCTUnwrap(PhonemePack.named("jyutping"))
        XCTAssertEqual(j.orderedKeys(.tones), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(j.orderedKeys(.codas), ["i", "u", "m", "n", "ng", "p", "t", "k"])
    }

    // MARK: Typed text

    func testKurmanjiText() throws {
        let k = try XCTUnwrap(PhonemePack.named("kurmanji"))
        let xwede = k.parseSyllableText("xwedê")
        XCTAssertEqual(xwede.map { k.romanization(of: $0.parts) }, ["xwe", "dê"])
        XCTAssertEqual(xwede[0].parts.onset, .cluster(["x", "w"]))
        XCTAssertEqual(xwede.map(\.parts.wordStart), [true, nil])
        XCTAssertEqual(k.parseSyllableText("dinyayê").map { k.romanization(of: $0.parts) }, ["din", "ya", "yê"])
        XCTAssertEqual(try one("kurmanji", "pirr").coda, .single("rr"))
        XCTAssertEqual(try one("kurmanji", "Şev").onset, .single("ş"), "capitals are read")
        // a decomposed ḵ (k + combining macron below) is the pack's key
        XCTAssertEqual(try one("kurmanji", "k\u{0331}a").onset?.single, "ḵ")
        XCTAssertEqual(k.parseSyllableText("ba7").first?.errors.map(\.code), ["key-unknown"])
        XCTAssertEqual(k.parseSyllableText("st").first?.errors.map(\.code), ["nucleus-missing"])
    }

    func testHindiText() throws {
        let h = try XCTUnwrap(PhonemePack.named("hindi-urdu"))
        XCTAssertEqual(try one("hindi-urdu", "bā"), SyllableParts(onset: .single("ba"), nucleus: "ā", wordStart: true))
        XCTAssertEqual(try one("hindi-urdu", "kha").onset, .single("kha"))
        XCTAssertEqual(try one("hindi-urdu", "ge").nucleus, "ē", "plain e is the long vowel")
        let bul = try one("hindi-urdu", "bul")
        XCTAssertEqual(h.romanization(of: bul), "bul")
        XCTAssertEqual(bul.coda, .single("la"))
        let deva = try one("hindi-urdu", "बा")
        XCTAssertEqual(deva.orthography, "बा")
        XCTAssertEqual(h.romanization(of: deva), "bā")
        XCTAssertEqual(h.devanagari(onset: .single("ba"), nucleus: "ā", coda: nil), "बा")
        XCTAssertEqual(h.devanagari(onset: nil, nucleus: "ī", coda: nil), "ई")
        XCTAssertEqual(h.parseSyllableText("sajana").map { h.romanization(of: $0.parts) }, ["sa", "ja", "na"])
        XCTAssertEqual(h.parseSyllableText("stra").first?.errors.map(\.code), ["cluster-not-allowed"])
    }

    func testJyutpingText() throws {
        let j = try XCTUnwrap(PhonemePack.named("jyutping"))
        let sik = try one("jyutping", "食 sik6")
        XCTAssertEqual(sik, SyllableParts(onset: .single("s"), nucleus: "i", coda: .single("k"), tone: "6", orthography: "食", wordStart: true))
        XCTAssertEqual(j.romanization(of: sik), "sik6")
        let m = try one("jyutping", "m4")
        XCTAssertNil(m.onset); XCTAssertNil(m.nucleus)
        XCTAssertEqual(m.coda, .single("m"))
        XCTAssertEqual(j.romanization(of: m), "m4")
        XCTAssertEqual(try one("jyutping", "ngo5").onset, .single("ng"))
        XCTAssertEqual(try one("jyutping", "gwong2").onset, .single("gw"))
        XCTAssertEqual(j.parseSyllableText("sik6faan6").map { j.romanization(of: $0.parts) }, ["sik6", "faan6"])
        XCTAssertEqual(j.parseSyllableText("sik").first?.notes.map(\.code), ["tone-missing"])
        XCTAssertEqual(j.parseSyllableText("sox1").first?.errors.map(\.code), ["final-unknown"])
        XCTAssertNil(j.romanization(onset: nil, nucleus: "e", coda: .single("i2"), tone: nil), "not a final")
    }

    // MARK: Create over a run

    func testCreateOverARunInEachTradition() throws {
        for (pack, text, roman) in [("kurmanji", "xwe", "xwe"), ("hindi-urdu", "bā", "bā"), ("jyutping", "sik6", "sik6")] {
            var p = piece(pack)
            let out = try p.setSyllable(track: 0, from: "t1", to: "t2", parts: try one(pack, text))
            XCTAssertEqual(out.anchor, "t1", pack)
            let s = try XCTUnwrap(p.syllable(track: 0, anchor: "t1"))
            XCTAssertEqual(s.romanization, roman, pack)
            XCTAssertEqual(s.lyricSource, "human", pack)
            XCTAssertEqual(s.lyricVowel, s.nucleus, pack)
            XCTAssertEqual(s.wordStart, true, pack)
            XCTAssertEqual(s.anchorT, 0, pack)
            XCTAssertEqual(p.syllableExtent(track: 0, anchor: "t1"), ["t1", "t2", "t3"], "held to the silence: \(pack)")
            XCTAssertEqual(out.note, "“\(roman)” is held on to note 3 until the next syllable starts.", pack)
            try settled(p)
        }
    }

    func testKurmanjiOrthographyIsTheRomanizationAndHindiProjects() throws {
        var k = piece("kurmanji")
        try k.setSyllable(track: 0, from: "t1", to: "t1", parts: try one("kurmanji", "Xwe"))
        XCTAssertEqual(k.syllable(track: 0, anchor: "t1")?.orthography, "xwe")

        var h = piece("hindi-urdu")
        try h.setSyllable(track: 0, from: "t1", to: "t3", parts: try one("hindi-urdu", "bul"))
        let row = h.phraseGrid[0][0].trajectoryGrid[0]
        XCTAssertEqual(row.prefix(3).map(\.vowel), ["u", "u", "u"], "the legacy fields are the projection")
        XCTAssertEqual(row[0].startConsonant, "ba")
        XCTAssertEqual(row[2].endConsonant, "la")
        try settled(h)
    }

    func testARunReplacesTheSyllablesThatStartInIt() throws {
        var p = piece("kurmanji")
        try p.setSyllable(track: 0, from: "t1", to: "t1", parts: try one("kurmanji", "xwe"))
        try p.setSyllable(track: 0, from: "t2", to: "t2", parts: try one("kurmanji", "dê"))
        try p.setSyllable(track: 0, from: "t3", to: "t3", parts: try one("kurmanji", "ya"))
        XCTAssertEqual(Array(anchors(p).prefix(3)), ["t1", "t2", "t3"])
        XCTAssertEqual(p.syllablesReplaced(track: 0, from: "t1", to: "t2").map(\.romanization), ["xwe", "dê"])
        try p.setSyllable(track: 0, from: "t2", to: "t1", parts: try one("kurmanji", "ber"))
        XCTAssertEqual(Array(anchors(p).prefix(2)), ["t1", "t3"], "either order; ya keeps its start")
        XCTAssertEqual(p.syllable(track: 0, anchor: "t1")?.romanization, "ber")
        try settled(p)
    }

    func testASyllableHeldPastTheRunRestartsAfterIt() throws {
        var p = piece("kurmanji")
        try p.setSyllable(track: 0, from: "t1", to: "t3", parts: try one("kurmanji", "xwe"))
        // a new syllable on the first note only: xwe keeps its text on the notes after it
        try p.setSyllable(track: 0, from: "t1", to: "t1", parts: try one("kurmanji", "ber"))
        XCTAssertEqual(Array(anchors(p).prefix(2)), ["t1", "t2"])
        XCTAssertEqual(p.syllable(track: 0, anchor: "t2")?.romanization, "xwe")
        try settled(p)
    }

    func testARunStopsAtASilenceAndCannotStartOnOne() throws {
        var p = piece("kurmanji")
        try p.setSyllable(track: 0, from: "t4", to: "t5", parts: try one("kurmanji", "dê"))
        let out = try p.setSyllable(track: 0, from: "t3", to: "t5", parts: try one("kurmanji", "ya"))
        XCTAssertEqual(out.note, "“ya” stops at the silence at note 4.")
        XCTAssertEqual(p.syllable(track: 0, anchor: "t4")?.romanization, "dê", "what follows the silence is left alone")
        XCTAssertEqual(p.syllableExtent(track: 0, anchor: "t3"), ["t3"])
        // a run that begins on the silence starts on its first sounding note
        XCTAssertEqual(try p.setSyllable(track: 0, from: "s1", to: "t4", parts: try one("kurmanji", "ber")).anchor, "t4")
        XCTAssertThrowsError(try p.setSyllable(track: 0, from: "s1", to: "s1", parts: try one("kurmanji", "ya"))) {
            XCTAssertEqual("\($0)", "A syllable cannot start on a silence.")
        }
        XCTAssertThrowsError(try p.setSyllable(track: 0, from: "t1", to: "t1", parts: SyllableParts())) {
            XCTAssertEqual("\($0)", "Pick or type a sound first: a syllable needs at least one.")
        }
        // t1 was never given a syllable: the repair holds its place with an empty one
        try settled(p, allowing: ["nucleus-missing"])
    }

    // MARK: Parts, move, merge

    func testPartsOfAnExistingSyllable() throws {
        var j = piece("jyutping")
        try j.setSyllable(track: 0, from: "t1", to: "t3", parts: try one("jyutping", "食 sik6"))
        XCTAssertEqual(j.syllable(track: 0, anchor: "t1")?.orthography, "食")
        // a pick changes the keys and leaves the character alone
        var parts = SyllableParts(of: try XCTUnwrap(j.syllable(track: 0, anchor: "t1")))
        parts.tone = "1"
        try j.setSyllableParts(track: 0, anchor: "t1", parts: parts)
        let s = try XCTUnwrap(j.syllable(track: 0, anchor: "t1"))
        XCTAssertEqual([s.romanization, s.orthography, s.tone], ["sik1", "食", "1"])
        XCTAssertEqual(s.wordStart, true, "kept")
        try settled(j)

        var h = piece("hindi-urdu")
        try h.setSyllable(track: 0, from: "t1", to: "t3", parts: try one("hindi-urdu", "बा"))
        var hp = SyllableParts(of: try XCTUnwrap(h.syllable(track: 0, anchor: "t1")))
        hp.nucleus = "ī"
        let out = try h.setSyllableParts(track: 0, anchor: "t1", parts: hp)
        XCTAssertEqual(out.note, "The typed Devanagari no longer matched, so it was cleared.")
        XCTAssertNil(h.syllable(track: 0, anchor: "t1")?.orthography)
        XCTAssertEqual(h.phraseGrid[0][0].trajectoryGrid[0][1].vowel, "ī")
        try settled(h)
    }

    func testMoveAStart() throws {
        var p = piece("kurmanji")
        try p.setSyllable(track: 0, from: "t1", to: "t1", parts: try one("kurmanji", "xwe"))
        try p.setSyllable(track: 0, from: "t2", to: "t2", parts: try one("kurmanji", "dê"))
        XCTAssertEqual(try p.moveSyllableStart(track: 0, anchor: "t2", by: 1).anchor, "t3")
        XCTAssertEqual(p.syllableExtent(track: 0, anchor: "t1"), ["t1", "t2"], "the neighbour grew")
        XCTAssertThrowsError(try p.moveSyllableStart(track: 0, anchor: "t3", by: 1)) {
            XCTAssertEqual("\($0)", "A syllable cannot start on a silence.")
        }
        XCTAssertThrowsError(try p.moveSyllableStart(track: 0, anchor: "t1", by: 1)) {
            XCTAssertEqual("\($0)", "The first note after a silence must start a syllable, so this start cannot move right.")
        }
        XCTAssertEqual(try p.moveSyllableStart(track: 0, anchor: "t3", by: -1).anchor, "t2")
        XCTAssertThrowsError(try p.moveSyllableStart(track: 0, anchor: "t2", by: -1)) {
            XCTAssertEqual("\($0)", "That note already starts “xwe”.")
        }
        try p.setSyllable(track: 0, from: "t4", to: "t4", parts: try one("kurmanji", "ya"))
        XCTAssertThrowsError(try p.moveSyllableStart(track: 0, anchor: "t4", by: -1)) {
            XCTAssertEqual("\($0)", "A syllable cannot reach back across a silence.")
        }
        try settled(p)
    }

    func testMergeIntoThePrevious() throws {
        var p = piece("kurmanji")
        try p.setSyllable(track: 0, from: "t1", to: "t1", parts: try one("kurmanji", "xwe"))
        try p.setSyllable(track: 0, from: "t2", to: "t2", parts: try one("kurmanji", "dê"))
        let out = try p.mergeSyllableIntoPrevious(track: 0, anchor: "t2")
        XCTAssertEqual(out.anchor, "t1")
        XCTAssertEqual(out.note, "“dê” joined “xwe”.")
        XCTAssertEqual(p.syllableExtent(track: 0, anchor: "t1"), ["t1", "t2", "t3"])
        XCTAssertThrowsError(try p.mergeSyllableIntoPrevious(track: 0, anchor: "t1")) {
            XCTAssertEqual("\($0)", "“xwe” follows a silence, so it has no previous syllable to join.")
        }
        try settled(p)
    }

    // MARK: Where it is refused

    func testRefusedWithoutATraditionOrOffAVocalTrack() throws {
        var none = Piece.fromJSON(T.piece([T.phrase("p1", Self.notes())]))
        XCTAssertThrowsError(try none.setSyllable(track: 0, from: "t1", to: "t1", parts: SyllableParts(nucleus: "a"))) {
            XCTAssertEqual("\($0)", "Set a tradition first (Edit Transcription ▸ Edit Tradition…).")
        }
        var sitar = Piece.fromJSON(T.piece([T.phrase("p1", Self.notes())], system: .object(["phonology": .string("kurmanji")]), instrument: "Sitar"))
        XCTAssertThrowsError(try sitar.setSyllable(track: 0, from: "t1", to: "t1", parts: SyllableParts(nucleus: "a"))) {
            XCTAssertEqual("\($0)", "Syllables go on vocal tracks.")
        }
    }

    /// A phrase that arrived without the key (its syllables are only healed in memory) takes
    /// the edit: the heal is persisted first.
    func testEditLandsOnAPhraseWithoutStoredSyllables() throws {
        var p = Piece.fromJSON(T.piece([T.phrase("p1", Self.notes())], system: .object(["phonology": .string("kurmanji")])))
        try p.setSyllable(track: 0, from: "t1", to: "t2", parts: try one("kurmanji", "xwe"))
        XCTAssertEqual(p.syllable(track: 0, anchor: "t1")?.romanization, "xwe")
        // The note after the silence must start a syllable too: the tier's repair puts an empty
        // one there, to be filled in (it reads as nucleus-missing until then).
        XCTAssertEqual(anchors(p), ["t1", "t4"])
        try settled(p, allowing: ["nucleus-missing"])
    }
}
