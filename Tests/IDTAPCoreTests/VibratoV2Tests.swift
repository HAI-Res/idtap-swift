import XCTest
@testable import IDTAPCore

/// Vibrato v2 (idtap-contract PROP-6) against the reference implementation's own golden fixture
/// (`VibratoV2Golden`, copied from idtap-platform's vibrato-v2-golden.json): the v2 curve for
/// arbitrary rate, extent ramp and phase, and the lossless heal of every stored v1 shape —
/// numbers or strings, integer or not — to 1e-9 relative, at 21 and at 201 sample points. No
/// golden double is compared exactly: libm's cos/pow differ by an ulp between macOS (where the
/// fixture was dumped) and Linux, so the tightest tolerance used is 1e-12 relative.
final class VibratoV2Tests: XCTestCase {

    private struct Golden {
        let ratios: Ratios
        let fundamental: Double
        let xs21: [Double]
        let xs201: [Double]
        let cases: [JSONValue]
    }

    private func golden() throws -> Golden {
        let g = try JSONValue.parse(VibratoV2Golden.json)
        return Golden(ratios: (g["ratios"]?.arrayValue ?? []).map(RatioEntry.from),
                      fundamental: g["fundamental"]?.doubleValue ?? 0,
                      xs21: (g["xs21"]?.arrayValue ?? []).compactMap(\.doubleValue),
                      xs201: (g["xs201"]?.arrayValue ?? []).compactMap(\.doubleValue),
                      cases: g["cases"]?.arrayValue ?? [])
    }

    private func load(_ c: JSONValue, _ g: Golden) -> Trajectory {
        Trajectory.fromJSON(c["input"] ?? .null, ratios: g.ratios, fundamental: g.fundamental)
    }

    func testGoldenContextMatchesTheTrajectoryGolden() throws {
        let g = try golden()
        let raga = Raga(name: "Yaman", fundamental: 246)
        XCTAssertEqual(raga.fundamental, g.fundamental)
        assertRelativelyEqual(raga.stratifiedRatios.flatMap(\.flattened), g.ratios.flatMap(\.flattened),
                              1e-12, "golden ratios")
        XCTAssertEqual(g.cases.count, 8)
        XCTAssertEqual(g.xs21.count, 21)
        XCTAssertEqual(g.xs201.count, 201)
    }

    /// Every case: the loaded vibObj (healed when v1), the shape at 21 and 201 points, and the
    /// wire form written back.
    func testComputeAndHealMatchTheReferenceImplementation() throws {
        let g = try golden()
        for c in g.cases {
            let name = c.string("name") ?? "?"
            let t = load(c, g)
            XCTAssertEqual(t.id, 13, name)
            assertRelativelyEqual(t.durTot, c.double("durTot") ?? .nan, 1e-12, "\(name) durTot")
            assertRelativelyEqual(t.logFreqs, (c.array("logFreqs") ?? []).compactMap(\.doubleValue),
                                  1e-12, "\(name) logFreqs")

            let want = c["vibObj"] ?? .null
            assertRelativelyEqual([t.vibObj.rate, t.vibObj.extentStart, t.vibObj.extentEnd,
                                   t.vibObj.vertOffset, t.vibObj.phase],
                                  [want.double("rate") ?? .nan, want.double("extentStart") ?? .nan,
                                   want.double("extentEnd") ?? .nan, want.double("vertOffset") ?? .nan,
                                   want.double("phase") ?? .nan], 1e-12, "\(name) vibObj")

            for (xs, key) in [(g.xs21, "values21"), (g.xs201, "values201")] {
                let wantValues = (c.array(key) ?? []).compactMap(\.doubleValue)
                XCTAssertEqual(wantValues.count, xs.count, "\(name) \(key) length")
                for (i, x) in xs.enumerated() {
                    assertRelativelyEqual(t.compute(x), wantValues[i], 1e-9, "\(name) compute(\(x))")
                }
            }
            // The wire form, byte for byte, minus two keys. `vibObj` is compared numerically above
            // (its healed rate is a computed double). `articulations`: the fixture's inputs carry
            // no such key, and the TS loader always hands the constructor an articulations object
            // (so: none) where the Swift loader passes nil (so: the sitar default pluck). That
            // predates PROP-6 and is not what this test pins.
            XCTAssertEqual(Self.without(["articulations", "vibObj"], t.toJSON()).serialized(),
                           Self.without(["articulations", "vibObj"], c["json"] ?? .null).serialized(), "\(name) toJSON")
            XCTAssertNotNil(t.toJSON()["vibObj"], "\(name) toJSON carries a vibObj")
        }
    }

    private static func without(_ keys: [String], _ v: JSONValue) -> JSONValue {
        guard case .object(var o) = v else { return v }
        for k in keys { o.removeValue(forKey: k) }
        return .object(o)
    }

    /// The four v1 cases are the lossless-heal proof: the healed object is exactly what the spec
    /// prescribes, and a v1 document written back is v2 with no v1 key left.
    func testLegacyVibratoHealsLosslessly() throws {
        let g = try golden()
        let legacy = g.cases.filter { ($0["input"]?["vibObj"]?["periods"]) != nil }
        XCTAssertEqual(legacy.count, 4)
        for c in legacy {
            let name = c.string("name") ?? "?"
            let input = c["input"]!["vibObj"]!
            let t = load(c, g)
            let periods = input["periods"]?.doubleValue ?? Double(input["periods"]?.stringValue ?? "") ?? .nan
            let extent = input["extent"]?.doubleValue ?? Double(input["extent"]?.stringValue ?? "") ?? .nan
            XCTAssertEqual(t.vibObj.rate, periods / t.durTot, accuracy: 1e-15, "\(name) rate = periods / durTot")
            XCTAssertEqual(t.vibObj.extentStart, extent, "\(name) extentStart")
            XCTAssertEqual(t.vibObj.extentEnd, extent, "\(name) extentEnd")
            XCTAssertEqual(t.vibObj.vertOffset, input["vertOffset"]?.doubleValue, "\(name) vertOffset")
            XCTAssertEqual(t.vibObj.phase, (input["initUp"]?.boolValue ?? false) ? .pi : 0, "\(name) phase")
            let out = t.toJSON()["vibObj"]
            XCTAssertNil(out?["periods"], "\(name) no v1 key on the wire")
            XCTAssertNil(out?["initUp"], "\(name) no v1 key on the wire")
            XCTAssertNil(out?["extent"], "\(name) no v1 key on the wire")
        }
    }

    /// The heal coerces like JavaScript `Number()`: strings become numbers, and a non-integer
    /// `periods` is used as stored, not truncated.
    func testStringValuedLegacyFieldsAreCoerced() throws {
        let v = VibratoObject.fromJSON(.object([
            "periods": .string("3.5"), "extent": .string("0.055"),
            "vertOffset": .string("0.0209"), "initUp": .bool(true),
        ]), durTot: 0.474)
        XCTAssertEqual(v.rate, 3.5 / 0.474, accuracy: 1e-15)
        XCTAssertEqual(v.extentStart, 0.055)
        XCTAssertEqual(v.extentEnd, 0.055)
        XCTAssertEqual(v.vertOffset, 0.0209)
        XCTAssertEqual(v.phase, .pi)
        // `initUp: false` heals to phase 0; a missing one is falsy, as in the reference.
        XCTAssertEqual(VibratoObject.fromJSON(.object(["periods": .number(2), "initUp": .bool(false)]), durTot: 1).phase, 0)
        XCTAssertEqual(VibratoObject.fromJSON(.object(["periods": .number(2)]), durTot: 1).phase, 0)
        // A missing vertOffset heals to 0 (the reference's `Number(vibObj.vertOffset ?? 0)`).
        XCTAssertEqual(VibratoObject.fromJSON(.object(["periods": .number(2), "extent": .number(0.05)]), durTot: 1).vertOffset, 0)
    }

    /// PROP-6b: `vibObj` is written only for id 13; loaders accept one on any id and ignore it.
    func testVibObjIsWrittenOnlyForVibrato() throws {
        let raga = Raga(name: "Yaman", fundamental: 246)
        for id in 0...13 where id != 12 {
            let t = Trajectory(id: id, pitches: [Pitch(swara: 0, fundamental: raga.fundamental, ratios: raga.stratifiedRatios),
                                                 Pitch(swara: 2, fundamental: raga.fundamental, ratios: raga.stratifiedRatios),
                                                 Pitch(swara: 4, fundamental: raga.fundamental, ratios: raga.stratifiedRatios),
                                                 Pitch(swara: 6, fundamental: raga.fundamental, ratios: raga.stratifiedRatios),
                                                 Pitch(swara: 1, fundamental: raga.fundamental, ratios: raga.stratifiedRatios),
                                                 Pitch(swara: 3, fundamental: raga.fundamental, ratios: raga.stratifiedRatios)])
            XCTAssertEqual(t.toJSON()["vibObj"] != nil, id == 13, "id \(id)")
        }
        // A stray vibObj on a fixed trajectory loads without complaint and is dropped on write.
        let fixed = Trajectory.fromJSON(.object([
            "id": .number(0), "durTot": .number(1),
            "vibObj": .object(["periods": .number(8), "vertOffset": .number(0), "initUp": .bool(true), "extent": .number(0.05)]),
        ]), ratios: raga.stratifiedRatios, fundamental: raga.fundamental)
        XCTAssertNil(fixed.toJSON()["vibObj"])
        XCTAssertNil(fixed.extra["vibObj"], "vibObj is a known key, not an extra")
    }

    /// Fewer than one cycle computes with P = 1 but stores the rate as given.
    func testSubCycleRateIsNotRewritten() throws {
        let raga = Raga(name: "Yaman", fundamental: 246)
        let t = Trajectory(id: 13, pitches: [Pitch(swara: 0, fundamental: raga.fundamental, ratios: raga.stratifiedRatios)],
                           durTot: 0.3, vibObj: VibratoObject(rate: 1))
        XCTAssertEqual(t.toJSON()["vibObj"]?["rate"]?.doubleValue, 1)
        XCTAssertEqual(t.compute(0), 246, accuracy: 1e-9)
        XCTAssertEqual(t.compute(1), 246, accuracy: 1e-9)
    }
}
