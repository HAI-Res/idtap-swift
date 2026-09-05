import XCTest
@testable import IDTAPCore

/// Conformance against the idtap-contract golden fixtures — the Swift model is the third
/// implementation of this data model, so drift is the risk this file exists to catch.
/// Mirrors `idtap-platform/src/ts/tests/contract-conformance.test.ts`.
final class ContractConformanceTests: XCTestCase {

    func testContractFixturesArePresent() {
        if Contract.isRequired {
            XCTAssertTrue(Contract.isPresent,
                          "REQUIRE_CONTRACT=1 but no fixtures at \(Contract.directory.path)")
        }
    }

    func testPitchConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("pitch")
        XCTAssertFalse(fixtures.isEmpty)
        for fx in fixtures {
            let p = Pitch.fromJSON(fx.json["pitchJson"] ?? .object([:]),
                                   ratios: fx.contextRatios,
                                   fundamental: fx.contextFundamental)
            let e = fx.expected
            assertRelativelyEqual(p.frequency, e["frequency"]?.doubleValue ?? .nan, fx.tolerance,
                                  "\(fx.name) frequency")
            assertRelativelyEqual(p.logFreq, e["logFreq"]?.doubleValue ?? .nan, fx.tolerance,
                                  "\(fx.name) logFreq")
            XCTAssertEqual(p.numberedPitch, e["numberedPitch"]?.intValue, "\(fx.name) numberedPitch")
            XCTAssertEqual(p.chroma, e["chroma"]?.intValue, "\(fx.name) chroma")
            XCTAssertEqual(p.sargamLetter, e["sargamLetter"]?.stringValue, "\(fx.name) sargamLetter")
        }
    }

    func testRagaConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("raga")
        XCTAssertFalse(fixtures.isEmpty)
        for fx in fixtures {
            let raga = Raga.fromJSON(fx.json["ragaJson"] ?? .object([:]))
            let got = raga.stratifiedRatios.flatMap(\.flattened)
            assertRelativelyEqual(got, flattenNumbers(fx.expected["stratifiedRatios"]),
                                  fx.tolerance, "\(fx.name) stratifiedRatios")
            XCTAssertEqual(raga.fundamental, fx.expected["fundamental"]?.doubleValue,
                           "\(fx.name) fundamental")
        }
    }

    func testTrajectoryConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("trajectory")
        XCTAssertFalse(fixtures.isEmpty)
        for fx in fixtures {
            let t = Trajectory.fromJSON(fx.json["trajectoryJson"] ?? .object([:]),
                                        ratios: fx.contextRatios,
                                        fundamental: fx.contextFundamental)
            let e = fx.expected
            assertRelativelyEqual(t.freqs,
                                  (e["pitchFrequencies"]?.arrayValue ?? []).compactMap(\.doubleValue),
                                  fx.tolerance, "\(fx.name) pitchFrequencies")
            XCTAssertEqual(t.id, e["id"]?.intValue, "\(fx.name) id")
            XCTAssertEqual(t.durTot, e["durTot"]?.doubleValue, "\(fx.name) durTot")
            // `name` and `tags` are stripped from the wire and re-derived on load (TRAJ-1).
            XCTAssertEqual(t.name, e["derivedName"]?.stringValue, "\(fx.name) derivedName")
            if let wantTags = e["tagsDefault"]?.arrayValue {
                // `tagsDefault` pins the CANONICAL form: tags are stripped on the way out, so a
                // legacy trajectory's tags do not survive a save. Legacy tags are still readable.
                XCTAssertNil(t.toJSON()["tags"], "\(fx.name) must not re-emit tags")
                let reloaded = Trajectory.fromJSON(t.toJSON())
                XCTAssertEqual(reloaded.tags, wantTags.compactMap(\.stringValue), "\(fx.name) tags")
            }
        }
    }

    /// Articulation, Automation, Chikari and Group are pinned structurally: an instance must
    /// survive decode → encode with its required keys intact.
    func testStructuralConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        var checked = 0
        for entity in ["articulation", "automation", "chikari", "group", "meter"] {
            for fx in try Contract.fixtures(entity) {
                guard let instance = fx.json["instance"] else { continue }
                let encoded: JSONValue
                switch entity {
                case "articulation": encoded = Articulation.fromJSON(instance).toJSON()
                case "automation": encoded = Automation.fromJSON(instance).toJSON()
                case "chikari": encoded = Chikari.fromJSON(instance).toJSON()
                case "meter": encoded = Meter.fromJSON(instance).toJSON()
                default:
                    let trajs = (instance.array("trajectories") ?? []).map { Trajectory.fromJSON($0) }
                    encoded = Group.fromJSON(instance).toJSON(resolving: trajs)
                }
                for key in (fx.expected["requiredKeys"]?.arrayValue ?? []).compactMap(\.stringValue) {
                    XCTAssertNotNil(encoded[key], "\(entity)/\(fx.name) is missing \(key)")
                }
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 0)
    }

    /// Named values a fixture pins beyond the required keys.
    func testStructuralSemantics() throws {
        guard Contract.requireFixtures(self) else { return }
        for fx in try Contract.fixtures("articulation") {
            let a = Articulation.fromJSON(fx.json["instance"] ?? .object([:]))
            if a.stroke == "d" { XCTAssertEqual(a.strokeNickname, "da", fx.name) }
        }
        for fx in try Contract.fixtures("chikari") {
            let instance = fx.json["instance"] ?? .object([:])
            let c = Chikari.fromJSON(instance)
            XCTAssertEqual(c.fundamental, instance.double("fundamental"), fx.name)
            XCTAssertEqual(c.uniqueId, instance.string("uniqueId"), fx.name)
            // PROP-3: canonical output never re-emits `pitches`, legacy or not.
            XCTAssertNil(c.toJSON()["pitches"], "\(fx.name) must not re-emit pitches")
            // Legacy embedded pitches are still readable at their own tuning.
            for (i, p) in c.pitches.enumerated() {
                let want = instance.array("pitches")![i]
                XCTAssertEqual(p.swara, want.int("swara"), fx.name)
            }
        }
        // METER-1: `offsets` on the wire are the real PROPORTIONAL offsets, per pulse structure.
        for fx in try Contract.fixtures("meter") {
            guard let meterJSON = fx.json["meterJson"],
                  let want = fx.expected["pulseStructureOffsets"]?.arrayValue else { continue }
            let m = Meter.fromJSON(meterJSON)
            let got = m.pulseStructures.flatMap { $0 }.map(\.proportionalOffsets)
            XCTAssertEqual(got.count, want.count, "\(fx.name) pulse structure count")
            for (i, w) in want.enumerated() where i < got.count {
                assertRelativelyEqual(got[i], (w.arrayValue ?? []).compactMap(\.doubleValue),
                                      fx.tolerance, "\(fx.name) offsets[\(i)]")
            }
        }
        for fx in try Contract.fixtures("group") {
            let instance = fx.json["instance"] ?? .object([:])
            let g = Group.fromJSON(instance)
            XCTAssertEqual(g.id, instance.string("id"), fx.name)
            XCTAssertEqual(g.trajectoryUniqueIds, ["t0", "t1"], fx.name)
            XCTAssertEqual(g.trajectoryNums, [0, 1], fx.name)
        }
    }
}
