import XCTest
@testable import IDTAPCore

/// Trajectory behaviour, checked two ways:
///   • against golden values dumped from the reference TypeScript (`TrajectoryGolden`), which is
///     the bit-for-bit requirement in the brief;
///   • against the idtap-contract trajectory fixtures (see ContractConformanceTests).
final class TrajectoryTests: XCTestCase {

    private func goldenRaga() -> Raga { Raga(name: "Yaman", fundamental: 246) }

    private func pitch(_ spec: JSONValue, _ raga: Raga) -> Pitch {
        Pitch(swara: spec.int("swara") ?? 0,
              oct: spec.int("oct") ?? 0,
              raised: spec.bool("raised") ?? true,
              fundamental: raga.fundamental,
              ratios: raga.stratifiedRatios,
              logOffset: spec.double("logOffset") ?? 0)
    }

    /// The Swift Raga must produce the same threaded context the golden run used, or every
    /// frequency below would be off for an uninteresting reason.
    func testGoldenContextMatches() throws {
        let g = try JSONValue.parse(TrajectoryGolden.json)
        let raga = goldenRaga()
        XCTAssertEqual(raga.fundamental, g["fundamental"]?.doubleValue)
        assertRelativelyEqual(raga.stratifiedRatios.flatMap(\.flattened),
                              flattenNumbers(g["ratios"]), 1e-12, "golden ratios")
    }

    /// Golden doubles are matched to 1e-12 relative, not exactly: the golden was dumped on macOS
    /// and libm's cos/pow differ from Linux's in the last bit (the platform's own golden test hit
    /// one ulp on every case on Linux CI and uses the same tolerance).
    func testComputeMatchesTheReferenceImplementation() throws {
        let g = try JSONValue.parse(TrajectoryGolden.json)
        let raga = goldenRaga()
        let xs = (g["xs"]?.arrayValue ?? []).compactMap(\.doubleValue)
        let cases = g["cases"]?.arrayValue ?? []
        XCTAssertEqual(cases.count, 30)

        for c in cases {
            let name = c.string("name") ?? "?"
            let id = c.int("id") ?? 0
            var t = Trajectory(
                id: id,
                pitches: (c.array("inputPitches") ?? []).map { pitch($0, raga) },
                durTot: 2.0,
                durArray: c.doubles("inputDurArray"),
                slope: c.double("slope"),
                fundID12: id == 12 ? raga.fundamental : nil,
                vibObj: c["vibObj"].map { VibratoObject.fromJSON($0, durTot: 2.0) },
                uniqueId: "u-\(name)"
            )

            // The constructor's own decisions: the settled durArray, the surviving pitches, and
            // the articulations the shape implies (keys included).
            if let wantDur = c.doubles("durArray") {
                assertRelativelyEqual(t.durArray ?? [], wantDur, 1e-12, "\(name) durArray")
            } else {
                XCTAssertNil(t.durArray, "\(name) durArray should be nil")
            }
            XCTAssertEqual(t.pitches.count, c.int("pitchCount"), "\(name) pitch count")

            let wantArts = c.object("articulations") ?? [:]
            XCTAssertEqual(Set(t.articulations.keys), Set(wantArts.keys), "\(name) articulation keys")
            for (k, v) in wantArts {
                XCTAssertEqual(t.articulations[k]?.name, v.stringValue, "\(name) articulation @\(k)")
            }
            assertRelativelyEqual(t.logFreqs, (c.array("logFreqs") ?? []).compactMap(\.doubleValue),
                                  1e-12, "\(name) logFreqs")

            // …and then the shape itself.
            guard id != 12 else {
                XCTAssertEqual(t.compute(0), raga.fundamental, "\(name) silent holds the fundamental")
                continue
            }
            let wantValues = (c.array("values") ?? []).compactMap(\.doubleValue)
            let wantLog = (c.array("logValues") ?? []).compactMap(\.doubleValue)
            for (i, x) in xs.enumerated() {
                assertRelativelyEqual(t.compute(x), wantValues[i], 1e-12, "\(name) compute(\(x))")
                assertRelativelyEqual(t.compute(x, logScale: true), wantLog[i], 1e-12,
                                      "\(name) compute(\(x), log)")
            }
            _ = t
        }
    }

    // MARK: - Constructor behaviour

    func testIdsUnderFourAlwaysGetASingleSegmentDurArray() {
        for id in 0...3 {
            let t = Trajectory(id: id, pitches: [Pitch(), Pitch(swara: 2)], durArray: [0.3, 0.7])
            XCTAssertEqual(t.durArray, [1], "id \(id) overrides durArray")
        }
    }

    func testSitarGetsADefaultPluckAndVocalDoesNot() {
        let sitar = Trajectory(id: 0)
        XCTAssertEqual(sitar.articulations["0.00"]?.name, "pluck")
        XCTAssertEqual(sitar.articulations["0.00"]?.stroke, "d")
        XCTAssertEqual(sitar.articulations["0.00"]?.strokeNickname, "da")

        let vocal = Trajectory(id: 0, instrumentation: .vocalM)
        XCTAssertTrue(vocal.articulations.isEmpty)

        // An explicit pluck on a vocal part is stripped too.
        let vocalWithPluck = Trajectory(id: 0, articulations: ["0.00": Articulation(name: "pluck")],
                                        instrumentation: .vocalF)
        XCTAssertTrue(vocalWithPluck.articulations.isEmpty)
    }

    func testKrintinArticulationDirectionFollowsThePitches() {
        let up = Trajectory(id: 7, pitches: [Pitch(swara: 0), Pitch(swara: 2)])
        XCTAssertEqual(up.articulations["0.2"]?.name, "hammer-on")
        let down = Trajectory(id: 7, pitches: [Pitch(swara: 2), Pitch(swara: 0)])
        XCTAssertEqual(down.articulations["0.2"]?.name, "hammer-off")
    }

    /// The articulation keys are JS number strings, so thirds come out at full precision.
    func testArticulationKeysUseJavaScriptNumberFormatting() {
        let t = Trajectory(id: 8, pitches: [Pitch(), Pitch(swara: 2), Pitch(swara: 4)])
        XCTAssertEqual(Set(t.articulations.keys),
                       ["0.00", "0.3333333333333333", "0.6666666666666666"])
        XCTAssertEqual(t.articulations["0.3333333333333333"]?.name, "hammer-off")
        XCTAssertEqual(t.articulations["0.6666666666666666"]?.name, "slide")
    }

    func testZeroDurationSegmentsDropTheirPitch() {
        let t = Trajectory(id: 6,
                           pitches: [Pitch(swara: 0), Pitch(swara: 1), Pitch(swara: 2), Pitch(swara: 3)],
                           durArray: [0.5, 0, 0.5])
        XCTAssertEqual(t.durArray, [0.5, 0.5])
        // The pitch dropped is the one the zero-length segment led TO (index idx+1).
        XCTAssertEqual(t.pitches.map(\.swara), [0, 1, 3])
    }

    func testConsonantsFillInTheirTransliterations() {
        let t = Trajectory(id: 0, startConsonant: "ka", endConsonant: "ma")
        XCTAssertEqual(t.startConsonantHindi, "क")
        XCTAssertEqual(t.startConsonantIpa, "k")
        XCTAssertEqual(t.articulations["0.00"]?.name, "consonant")
        XCTAssertEqual(t.articulations["1.00"]?.stroke, "ma")
        XCTAssertEqual(t.endConsonantIpa, "m")
    }

    func testVowelFillsInItsTransliterations() {
        let t = Trajectory(id: 0, vowel: "ā")
        XCTAssertEqual(t.vowelIpa, "aː")
        XCTAssertEqual(t.vowelHindi, "आ")
        XCTAssertEqual(t.vowelEngTrans, "ā")
    }

    func testSilentTrajectoriesHaveNoAutomation() {
        XCTAssertNil(Trajectory(id: 12, pitches: [], fundID12: 246).automation)
        XCTAssertNotNil(Trajectory(id: 0).automation)
        XCTAssertEqual(Trajectory(id: 0).automation?.values.count, 2)
    }

    func testLegacyZeroKeyIsNormalisedToTwoDecimals() throws {
        let json = try JSONValue.parse("""
        {"id":0,"durTot":1,"pitches":[{"swara":0,"raised":true,"oct":0}],
         "articulations":{"0":{"name":"pluck","stroke":"d"}},"uniqueId":"x"}
        """)
        let t = Trajectory.fromJSON(json)
        XCTAssertNil(t.articulations["0"])
        XCTAssertEqual(t.articulations["0.00"]?.name, "pluck")
    }

    func testSlideAtStartRoundTrip() throws {
        let t = Trajectory(id: 11, pitches: [Pitch(swara: 0), Pitch(swara: 2)])
        XCTAssertEqual(t.durArray, [0.5, 0.5])
        XCTAssertEqual(t.articulations["0.5"]?.name, "slide")
        // id 11 shares id 7's step function.
        XCTAssertEqual(t.compute(0.25), t.pitches[0].frequency, accuracy: 1e-12)
        XCTAssertEqual(t.compute(0.75), t.pitches[1].frequency, accuracy: 1e-12)
    }

    func testJSONRoundTripIsStable() throws {
        let raga = Raga(name: "Yaman", fundamental: 246)
        let original = Trajectory(id: 4,
                                  pitches: [Pitch(swara: 0, fundamental: 246, ratios: raga.stratifiedRatios),
                                            Pitch(swara: 2, fundamental: 246, ratios: raga.stratifiedRatios),
                                            Pitch(swara: 4, fundamental: 246, ratios: raga.stratifiedRatios)],
                                  durTot: 3,
                                  durArray: [0.25, 0.75],
                                  slope: 2.5,
                                  vowel: "ā",
                                  uniqueId: "keep-me")
        let once = Trajectory.fromJSON(try JSONValue.parse(original.toJSON().serialized()),
                                       ratios: raga.stratifiedRatios, fundamental: raga.fundamental)
        let twice = Trajectory.fromJSON(try JSONValue.parse(once.toJSON().serialized()),
                                        ratios: raga.stratifiedRatios, fundamental: raga.fundamental)
        XCTAssertEqual(once, twice)
        XCTAssertEqual(once.uniqueId, "keep-me")
        XCTAssertEqual(once.durArray, [0.25, 0.75])
        XCTAssertEqual(once.slope, 2.5)
        XCTAssertEqual(once.vowel, "ā")
        XCTAssertEqual(once.freqs, original.freqs)
    }

    func testUnknownKeysSurviveARoundTrip() throws {
        let json = try JSONValue.parse("""
        {"id":0,"durTot":1,"pitches":[{"swara":0,"raised":true,"oct":0}],
         "uniqueId":"x","futureField":{"a":1}}
        """)
        let t = Trajectory.fromJSON(json)
        XCTAssertEqual(t.toJSON()["futureField"]?["a"]?.doubleValue, 1)
    }
}
