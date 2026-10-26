import XCTest
@testable import IDTAPCore

/// Ported from `idtap-platform/src/ts/tests/raga.test.ts`, concentrating on the count-mismatch
/// guard (raga.ts:315-358) that made 2022 transcriptions unloadable.
final class RagaTests: XCTestCase {

    func testDefaultRagaIsYaman() {
        let r = Raga()
        XCTAssertEqual(r.name, "Yaman")
        XCTAssertEqual(r.fundamental, 261.63)
        XCTAssertEqual(r.ruleSetNumPitches, 7)
        XCTAssertEqual(r.sargamLetters, ["S", "R", "G", "M", "P", "D", "N"])
        XCTAssertEqual(r.sargamNames, ["Sa", "Re", "Ga", "Ma", "Pa", "Dha", "Ni"])
        XCTAssertEqual(r.ratios.count, 7)
        XCTAssertEqual(r.ratios[0], 1)
        XCTAssertEqual(r.ratios[3], pow(2, 6.0 / 12), accuracy: 1e-12)  // tivra ma
    }

    func testGetPitchesAndFrequenciesStayOneToOne() {
        let r = Raga()
        let pitches = r.getPitches(low: 261.63, high: 261.63 * 1.999)
        XCTAssertEqual(pitches.count, 7)
        XCTAssertEqual(pitches.map(\.sargamLetter), ["S", "R", "G", "M", "P", "D", "N"])
        let freqs = r.getFrequencies(low: 261.63, high: 261.63 * 1.999)
        XCTAssertEqual(freqs.count, pitches.count)
        for (f, p) in zip(freqs, pitches) { XCTAssertEqual(f, p.frequency, accuracy: 1e-12) }
    }

    func testPitchNumbersRespectTheRuleSet() {
        let r = Raga()  // Yaman: no komal degrees, tivra ma
        XCTAssertEqual(r.getPitchNumbers(0, 11), [0, 2, 4, 6, 7, 9, 11])
        XCTAssertEqual(r.pitchNumberToSargamLetter(6), "M")
        XCTAssertNil(r.pitchNumberToSargamLetter(5))
        XCTAssertEqual(r.pitchNumberToSargamLetter(-12), "S")
        XCTAssertEqual(r.pitchNumberToScaleNumber(12), 7)
        XCTAssertEqual(r.scaleNumberToPitchNumber(7), 12)
    }

    func testChikariPitches() {
        let r = Raga()
        let c = r.chikariPitches
        XCTAssertEqual(c.count, 4)
        XCTAssertEqual(c[0]?.frequency, 261.63 * 4)
        XCTAssertEqual(c[1]?.frequency, 261.63 * 2)
        XCTAssertEqual(c[2]?.frequency ?? 0, pow(2, 7.0 / 12) * 261.63 * 2, accuracy: 1e-9)
        // Yaman has only raised ga → a ga chikari string.
        XCTAssertEqual(c[3]?.frequency ?? 0, pow(2, 4.0 / 12) * 261.63 * 2, accuracy: 1e-9)

        // Both ga variants present → the ga string goes silent.
        var bothGa = Raga()
        bothGa.ruleSet[2] = .variants(lowered: true, raised: true)
        XCTAssertNil(bothGa.chikariPitches[3])
    }

    func testPitchFromLogFreqQuantisesAndKeepsTheOffset() {
        let r = Raga()
        let target = log2(261.63 * pow(2, 4.0 / 12)) + 0.01
        let p = r.pitchFromLogFreq(target)
        XCTAssertEqual(p.swara, 2)
        XCTAssertTrue(p.raised)
        XCTAssertEqual(p.oct, 0)
        XCTAssertEqual(p.logOffset, 0.01, accuracy: 1e-9)
        XCTAssertEqual(p.logFreq, target, accuracy: 1e-9)

        let up = r.pitchFromLogFreq(log2(2 * 261.63) + 0.01)
        XCTAssertEqual(up.swara, 0)
        XCTAssertEqual(up.oct, 1)
        XCTAssertEqual(up.logOffset, 0.01, accuracy: 1e-8)
    }

    // MARK: - The count-mismatch regression (transcription 63445d13, "Mushtaq Ali Khan - Yaman")

    private let mismatchFundamental = 248.8843372467667
    private let storedRatios: [Double] = [
        1, 1.122462048309373, 1.2591935011032134, 1.4142135623730951,
        1.4983070768766815, 1.6817928305074292, 1.8790454984280236,
    ]
    private var storedTuning: [TuningEntry] {
        [
            .single(1),
            .variants(lowered: 1.0594630943592953, raised: 1.122462048309373),
            .variants(lowered: 1.189207115002721, raised: 1.2591935011032134),
            .variants(lowered: 1.3348398541700344, raised: 1.4142135623730951),
            .single(1.4983070768766815),
            .variants(lowered: 1.5874010519681994, raised: 1.6817928305074292),
            .variants(lowered: 1.7817974362806785, raised: 1.8790454984280236),
        ]
    }
    /// Yaman's db rules later gained komal ma → 8 pitches against 7 stored ratios.
    private var graftedRuleSet: [SwaraRule] {
        var rs = Raga.yamanRuleSet
        rs[3] = .variants(lowered: true, raised: true)
        return rs
    }

    func testMismatchedRatiosFallBackToTuningAndPreserveFrequencies() {
        let raga = Raga(name: "Yaman", fundamental: mismatchFundamental,
                        ruleSet: graftedRuleSet, ratios: storedRatios, tuning: storedTuning)
        // PROP-1: the stored ratios are preserved verbatim, never regenerated.
        XCTAssertEqual(raga.ratios, storedRatios)
        XCTAssertEqual(raga.ruleSetNumPitches, 8)

        let sr = raga.stratifiedRatios
        XCTAssertEqual(sr[0].scalarValue, 1)
        XCTAssertEqual(sr[1][1], storedRatios[1])          // re raised
        XCTAssertEqual(sr[3][1], storedRatios[3])          // tivra ma
        XCTAssertEqual(sr[3][0], storedTuning[3].lowered)  // the newly enabled komal ma
        XCTAssertEqual(sr[4].scalarValue, storedRatios[4]) // pa
        XCTAssertEqual(sr[6][1], storedRatios[6])          // ni raised

        let p = Pitch(swara: 3, raised: true, fundamental: mismatchFundamental, ratios: sr)
        XCTAssertEqual(p.frequency, storedRatios[3] * mismatchFundamental, accuracy: 1e-9)
    }

    func testAlignedCountsKeepPositionalBehaviour() {
        let raga = Raga(name: "Yaman", fundamental: mismatchFundamental,
                        ratios: storedRatios, tuning: storedTuning)
        let sr = raga.stratifiedRatios
        XCTAssertEqual(sr[0].scalarValue, storedRatios[0])
        XCTAssertEqual(sr[3][1], storedRatios[3])
    }

    func testFrequenciesPairOneToOneEvenWhenMismatched() {
        for raga in [
            Raga(name: "Yaman", fundamental: mismatchFundamental,
                 ruleSet: graftedRuleSet, ratios: storedRatios, tuning: storedTuning),
            Raga(name: "Yaman", fundamental: mismatchFundamental,
                 ratios: storedRatios, tuning: storedTuning),
        ] {
            let freqs = raga.getFrequencies(low: 100, high: 800)
            let pitches = raga.getPitches(low: 100, high: 800)
            XCTAssertEqual(freqs.count, pitches.count)
            for (f, p) in zip(freqs, pitches) { XCTAssertEqual(f, p.frequency, accuracy: 1e-10) }
        }
        let mismatched = Raga(name: "Yaman", fundamental: mismatchFundamental,
                              ruleSet: graftedRuleSet, ratios: storedRatios, tuning: storedTuning)
        XCTAssertEqual(mismatched.getFrequencies(low: mismatchFundamental,
                                                 high: mismatchFundamental * 1.999).count, 8)
    }

    func testPitchFromLogFreqAssignsTheRightSwaraOnMismatchedRagas() {
        let raga = Raga(name: "Yaman", fundamental: mismatchFundamental,
                        ruleSet: graftedRuleSet, ratios: storedRatios, tuning: storedTuning)
        let cases: [(Double, Int, Bool)] = [
            (storedTuning[3].raised, 3, true),
            (storedTuning[3].lowered, 3, false),
            (storedTuning[4].singleValue, 4, true),
            (storedTuning[6].raised, 6, true),
            (1, 0, true),
        ]
        for (ratio, swara, raised) in cases {
            let p = raga.pitchFromLogFreq(log2(ratio * mismatchFundamental))
            XCTAssertEqual(p.swara, swara, "ratio \(ratio)")
            XCTAssertEqual(p.raised, raised, "ratio \(ratio)")
            XCTAssertEqual(p.frequency, ratio * mismatchFundamental, accuracy: 1e-6)
        }
    }

    func testJSONRoundTripKeepsRatiosTuningAndRuleSet() throws {
        let raga = Raga(name: "Yaman", fundamental: mismatchFundamental,
                        ruleSet: graftedRuleSet, ratios: storedRatios, tuning: storedTuning)
        let again = Raga.fromJSON(try JSONValue.parse(raga.toJSON().serialized()))
        XCTAssertEqual(again.name, raga.name)
        XCTAssertEqual(again.fundamental, raga.fundamental)
        XCTAssertEqual(again.ratios, raga.ratios)
        XCTAssertEqual(again.ruleSet, raga.ruleSet)
        XCTAssertEqual(again.tuning, raga.tuning)
        XCTAssertEqual(again, raga)
    }

    func testGraftingARuleSetBeforeDecoding() throws {
        let stored = try JSONValue.parse("""
        {"name":"Bhairav","fundamental":246,"ratios":[1,1.05,1.26,1.33,1.5,1.58,1.88],
         "tuning":{"sa":1,"re":{"lowered":1.05,"raised":1.12},"ga":{"lowered":1.18,"raised":1.26},
                   "ma":{"lowered":1.33,"raised":1.41},"pa":1.5,
                   "dha":{"lowered":1.58,"raised":1.68},"ni":{"lowered":1.78,"raised":1.88}}}
        """)
        // Without a rule set the constructor defaults to Yaman's.
        XCTAssertEqual(Raga.fromJSON(stored).sargamLetters, ["S", "R", "G", "M", "P", "D", "N"])

        let rules = try JSONValue.parse("""
        {"rules":{"sa":true,"re":{"lowered":true,"raised":false},
                  "ga":{"lowered":false,"raised":true},"ma":{"lowered":true,"raised":false},
                  "pa":true,"dha":{"lowered":true,"raised":false},
                  "ni":{"lowered":false,"raised":true}}}
        """)
        let grafted = Raga.fromJSON(Raga.graftRuleSet(into: stored, rules: rules))
        XCTAssertEqual(grafted.sargamLetters, ["S", "r", "G", "m", "P", "d", "N"])
        XCTAssertEqual(grafted.ruleSetNumPitches, 7)
        // Aligned counts, so the stored ratios map positionally onto the Bhairav degrees.
        XCTAssertEqual(grafted.stratifiedRatios[1][0], 1.05)
    }

    /// RAGA-4: the DB's "Yaman" gained komal ma (8 pitches) after pieces were saved with 7
    /// ratios. A stored rule set must survive the DB fetch; only a legacy piece is healed.
    func testDBRulesNeverReplaceAStoredRuleSet() throws {
        let piece = try JSONValue.parse("""
        {"title":"t","durTot":2,"instrumentation":["Sitar"],
         "raga":{"name":"Yaman","fundamental":246,"ratios":[1,1.12,1.26,1.41,1.5,1.68,1.88],
                 "ruleSet":{"sa":true,"re":{"lowered":false,"raised":true},"ga":{"lowered":false,"raised":true},
                            "ma":{"lowered":false,"raised":true},"pa":true,
                            "dha":{"lowered":false,"raised":true},"ni":{"lowered":false,"raised":true}}}}
        """)
        let dbYaman = try JSONValue.parse("""
        {"rules":{"sa":true,"re":{"lowered":false,"raised":true},"ga":{"lowered":false,"raised":true},
                  "ma":{"lowered":true,"raised":true},"pa":true,
                  "dha":{"lowered":false,"raised":true},"ni":{"lowered":false,"raised":true}}}
        """)
        let kept = Piece.fromJSON(piece, ragaRules: dbYaman)
        XCTAssertEqual(kept.raga.ruleSetNumPitches, 7, "the DB rules replaced the piece's own")
        XCTAssertEqual(kept.raga.sargamLetters, ["S", "R", "G", "M", "P", "D", "N"])

        // A legacy piece (no ruleSet) still takes the DB rules.
        guard case .object(var obj) = piece, case .object(var raga)? = obj["raga"] else { return XCTFail() }
        raga["ruleSet"] = nil
        obj["raga"] = .object(raga)
        let healed = Piece.fromJSON(.object(obj), ragaRules: dbYaman)
        XCTAssertEqual(healed.raga.ruleSetNumPitches, 8)
    }
}
