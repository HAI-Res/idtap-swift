import XCTest
@testable import IDTAPCore

/// The Tradition picker's model (Jon, 2026-11-13; choices instead of refusals, Raymond
/// 2026-11-15): new pieces, explicit Hindustani, back to not set, and the cost a switch states
/// before it clears a vocal track's phonemes.
final class TraditionTests: XCTestCase {
    typealias T = SyllableTierTests

    func piece(_ trajs: [JSONValue], system: JSONValue? = nil, syllables: JSONValue? = nil,
               instrument: String = "Vocal (F)") -> Piece {
        Piece.fromJSON(T.piece([T.phrase("p1", trajs, syllables: syllables)], system: system, instrument: instrument))
    }

    func testNewPieceSystems() {
        XCTAssertNil(Tradition.hindustani.systemForNewPiece, "Hindustani leaves system absent")
        XCTAssertEqual(Tradition.cantonese.systemForNewPiece?.json, .object(["phonology": .string("jyutping")]))
        XCTAssertEqual(Tradition.kurmanji.systemForNewPiece?.json, .object(["phonology": .string("kurmanji")]))
        var p = Piece.newTranscription(title: "t", ragaName: "Yaman", fundamental: 220, instrument: .vocalF, duration: 10)
        p.system = Tradition.cantonese.systemForNewPiece
        let saved = p.toJSON()
        XCTAssertEqual(saved["system"], .object(["phonology": .string("jyutping")]), "the system is in the saved (and uploaded) document")
        let again = Piece.fromJSON(saved)
        XCTAssertEqual(again.tradition, .cantonese)
        XCTAssertFalse(again.legacyPhonemeEditorsShown, "no Cantonese editor in the app yet")
        XCTAssertEqual(again.raga.name, "Yaman", "a raga is still required")
    }

    func testExplicitHindustaniPersistsTheHealOnTheNextSave() throws {
        var p = piece([T.traj("t1", vowel: "ā", start: "ba"), T.traj("t2", vowel: "ā")])
        XCTAssertNil(p.system)
        XCTAssertTrue(p.legacyPhonemeEditorsShown)
        XCTAssertNil(p.phraseGrid[0][0].syllables)
        try p.setTradition(.hindustani)
        XCTAssertEqual(p.system?.json, .object(["phonology": .string("hindi-urdu")]))
        XCTAssertTrue(p.legacyPhonemeEditorsShown, "Hindi pieces keep the vowel editors, through the tier")
        let saved = p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?.first
        XCTAssertEqual(saved?["syllables"]?.arrayValue?.count, 1, "the heal goes out on the next save")
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0].map(\.vowel), ["ā", "ā"], "and the vowels stay")
    }

    func testSwitchingAwayFromHindiStatesTheCostAndClearsOnlyWhenAsked() throws {
        var legacy = piece([T.traj("t1", vowel: "ā", start: "ba"), T.traj("t2")])
        let cost = legacy.traditionChangeCost(to: .cantonese)
        XCTAssertEqual(cost.tracks.map(\.hindiPhonemes), [1])
        XCTAssertTrue(cost.summary.contains("1 trajectory with Hindi vowels or consonants"), cost.summary)
        XCTAssertThrowsError(try legacy.setTradition(.kurmanji), "not without clearing")
        XCTAssertNil(legacy.system, "nothing changed")
        try legacy.setTradition(.kurmanji, clearingPhonemes: true)
        XCTAssertEqual(legacy.tradition, .kurmanji)
        let t1 = legacy.phraseGrid[0][0].trajectoryGrid[0][0]
        XCTAssertNil(t1.vowel); XCTAssertNil(t1.startConsonant)
        XCTAssertNil(t1.articulations["0.00"], "the consonant articulation goes too")
        XCTAssertEqual(legacy.phraseGrid[0][0].syllables, [], "an empty tier in the new set")

        // A Cantonese tier back to Hindi: its syllables are counted and cleared.
        var canto = piece([T.traj("t1")], system: .object(["phonology": .string("jyutping")]),
                          syllables: .array([T.syl("t1", ["nucleus": .string("aa"), "lyric": .object(["vowel": .string("aa"), "source": .string("human")])])]))
        XCTAssertEqual(canto.traditionChangeCost(to: .hindustani).tracks.map(\.syllables), [1])
        XCTAssertEqual(canto.traditionChangeCost(to: nil).tracks.map(\.syllables), [1], "not set is Hindi too")
        try canto.setTradition(nil, clearingPhonemes: true)
        XCTAssertNil(canto.system, "back to not set")
        XCTAssertNil(canto.phraseGrid[0][0].syllables)
        XCTAssertEqual(canto.tradition, .hindustani)
    }

    func testHindiNamedOrNotCostsNothing() throws {
        var p = piece([T.traj("t1", vowel: "ā")])
        XCTAssertTrue(p.traditionChangeCost(to: .hindustani).isFree)
        try p.setTradition(.hindustani)
        XCTAssertTrue(p.namesTradition)
        XCTAssertTrue(p.traditionChangeCost(to: nil).isFree)
        try p.setTradition(nil)
        XCTAssertNil(p.system, "the tradition can be unset again")
        XCTAssertFalse(p.namesTradition)
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0][0].vowel, "ā", "and the vowels stay")
    }

    func testSwitchingIsAllowedWithoutVocalPhonemes() throws {
        // An empty vocal track, and a sitar track with the editor's default 'a' (not text).
        var p = Piece.fromJSON(.object([
            "phraseGrid": .array([.array([T.phrase("p1", [T.silence("s1")])]), .array([T.phrase("q1", [T.traj("u1", vowel: "a")])])]),
            "instrumentation": .strings(["Vocal (F)", "Sitar"]), "title": .string("t"),
        ]))
        XCTAssertTrue(p.traditionChangeCost(to: .kurmanji).isFree)
        try p.setTradition(.kurmanji)
        XCTAssertEqual(p.tradition, .kurmanji)
        XCTAssertEqual(p.phraseGrid[1][0].trajectoryGrid[0].first?.vowel, "a", "the sitar track is untouched")
        try p.setTradition(.cantonese)
        XCTAssertEqual(p.system?.json, .object(["phonology": .string("jyutping")]))
    }

    func testOtherSystemComponentsAreKept() throws {
        var p = piece([T.silence("s1")], system: .object(["phonology": .string("kurmanji"), "rhythm": .string("usul"), "x-notes": .string("Dengbêj")]))
        try p.setTradition(.cantonese)
        XCTAssertEqual(p.system?.json, .object(["phonology": .string("jyutping"), "rhythm": .string("usul"), "x-notes": .string("Dengbêj")]))
    }

    func testUnsettingKeepsOtherComponents() throws {
        var p = piece([T.silence("s1")], system: .object(["phonology": .string("kurmanji"), "rhythm": .string("usul")]))
        try p.setTradition(nil)
        XCTAssertEqual(p.system?.json, .object(["rhythm": .string("usul")]))
        XCTAssertEqual(p.tradition, .hindustani)
    }

    func testAnUnknownPhonologyHasNoTradition() {
        let p = piece([T.silence("s1")], system: .object(["phonology": .string("x-unknown")]))
        XCTAssertNil(p.tradition)
    }

    /// The raga and Sa fields take each tradition's own words.
    func testPitchLabelsFollowTradition() {
        XCTAssertEqual(Tradition.hindustani.pitchSetLabel, "Raga")
        XCTAssertEqual(Tradition.hindustani.tonicLabel, "Sa")
        XCTAssertEqual(Tradition.cantonese.pitchSetLabel, "Scale")
        XCTAssertEqual(Tradition.cantonese.tonicLabel, "Tonic")
        XCTAssertEqual(Tradition.kurmanji.pitchSetLabel, "Maqam")
        XCTAssertEqual(Tradition.kurmanji.tonicLabel, "Tonic")
    }
}
