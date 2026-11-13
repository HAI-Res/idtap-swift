import XCTest
@testable import IDTAPCore

/// The Tradition picker's model (Jon, 2026-11-13): new pieces, explicit Hindustani, and the
/// refusals that keep a switch from erasing a vocal track's phonemes.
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
        XCTAssertFalse(again.legacyPhonemeEditorsShown)
        XCTAssertEqual(again.raga.name, "Yaman", "a raga is still required")
    }

    func testExplicitHindustaniPersistsTheHealOnTheNextSave() throws {
        var p = piece([T.traj("t1", vowel: "ā", start: "ba"), T.traj("t2", vowel: "ā")])
        XCTAssertNil(p.system)
        XCTAssertTrue(p.legacyPhonemeEditorsShown)
        XCTAssertNil(p.phraseGrid[0][0].syllables)
        try p.setTradition(.hindustani)
        XCTAssertEqual(p.system?.json, .object(["phonology": .string("hindi-urdu")]))
        XCTAssertFalse(p.legacyPhonemeEditorsShown, "hidden with a system set, Hindi included")
        let saved = p.toJSON()["phraseGrid"]?.arrayValue?.first?.arrayValue?.first
        XCTAssertEqual(saved?["syllables"]?.arrayValue?.count, 1, "the heal goes out on the next save")
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0].map(\.vowel), ["ā", "ā"], "and the vowels stay")
    }

    func testSwitchingAwayFromHindiIsRefusedWhenAVocalTrackHasPhonemes() throws {
        var legacy = piece([T.traj("t1", vowel: "ā")])
        XCTAssertNotNil(legacy.traditionChangeRefusal(to: .cantonese))
        XCTAssertThrowsError(try legacy.setTradition(.kurmanji))
        XCTAssertNil(legacy.system, "nothing changed")

        var tiered = piece([T.traj("t1")], system: .object(["phonology": .string("hindi-urdu")]),
                           syllables: .array([T.syl("t1", ["lyric": .object(["vowel": .null, "source": .string("pack")])])]))
        XCTAssertNotNil(tiered.traditionChangeRefusal(to: .cantonese), "a non-empty tier")
        XCTAssertThrowsError(try tiered.setTradition(.cantonese))

        // A Cantonese tier can't become Hindi either: its keys would be unreadable.
        let canto = piece([T.traj("t1")], system: .object(["phonology": .string("jyutping")]),
                          syllables: .array([T.syl("t1", ["nucleus": .string("aa"), "lyric": .object(["vowel": .string("aa"), "source": .string("human")])])]))
        XCTAssertNotNil(canto.traditionChangeRefusal(to: .hindustani))
    }

    func testSwitchingIsAllowedWithoutVocalPhonemes() throws {
        // An empty vocal track, and a sitar track with the editor's default 'a' (not text).
        var p = Piece.fromJSON(.object([
            "phraseGrid": .array([.array([T.phrase("p1", [T.silence("s1")])]), .array([T.phrase("q1", [T.traj("u1", vowel: "a")])])]),
            "instrumentation": .strings(["Vocal (F)", "Sitar"]), "title": .string("t"),
        ]))
        XCTAssertNil(p.traditionChangeRefusal(to: .kurmanji))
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

    func testAnUnknownPhonologyHasNoTradition() {
        let p = piece([T.silence("s1")], system: .object(["phonology": .string("x-unknown")]))
        XCTAssertNil(p.tradition)
    }
}
