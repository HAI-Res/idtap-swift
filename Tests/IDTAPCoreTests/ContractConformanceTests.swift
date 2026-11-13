import XCTest
@testable import IDTAPCore

/// Conformance against the idtap-contract golden fixtures — the Swift model is the third
/// implementation of this data model, so drift is the risk this file exists to catch.
/// Mirrors `idtap-platform/src/ts/tests/contract-conformance.test.ts`.
final class ContractConformanceTests: XCTestCase {

    /// The contract version this port was built against (idtap-contract README "Versioning").
    /// Bumped only in the commit that implements the new semantics; a minor bump in the contract
    /// fails here until the port catches up. 0.2.0 is PROP-6: the vibObj v2 heal and the
    /// `id == 13` canonical rule. 0.3.0 is PROP-7/8/9: `system`, the syllable tier (heal,
    /// projection, re-homing, invariants, write guard) and the bundled phoneme packs
    /// (`ContractSyllableTests`). 0.3.1 is a PROP-9 data patch: display-only pack `hint`s, NFC
    /// pack keys, the `unreadable` guard reason.
    static let contractVersion = "0.3.1"

    func testContractVersionMatchesExactly() throws {
        guard Contract.requireFixtures(self) else { return }
        let manifest = try JSONValue.parse(Data(contentsOf: Contract.directory.appendingPathComponent("contract.json")))
        XCTAssertEqual(manifest["version"]?.stringValue, Self.contractVersion,
                       "contract.json version must equal CONTRACT_VERSION exactly; update the port, then the constant")
    }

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
            // PROP-6 (contract 0.2.0): the loaded vibObj (healed when the wire was v1), the curve
            // in Hz at the fixture's sample points, and whether the canonical form carries a
            // vibObj at all (only when id == 13). `attach` and `v1Equivalent` are informational.
            if let wantVib = e["vibObj"] {
                let v = t.vibObj
                assertRelativelyEqual([v.rate, v.extentStart, v.extentEnd, v.vertOffset, v.phase],
                                      ["rate", "extentStart", "extentEnd", "vertOffset", "phase"].map { wantVib.double($0) ?? .nan },
                                      fx.tolerance, "\(fx.name) vibObj")
            }
            if let xs = e["curveX"]?.arrayValue?.compactMap(\.doubleValue) {
                let want = (e["curveFrequencies"]?.arrayValue ?? []).compactMap(\.doubleValue)
                XCTAssertEqual(want.count, xs.count, "\(fx.name) curve length")
                assertRelativelyEqual(xs.map { t.compute($0) }, want, fx.tolerance, "\(fx.name) curveFrequencies")
            }
            if let inCanonical = e["vibObjInCanonical"]?.boolValue {
                XCTAssertEqual(t.toJSON()["vibObj"] != nil, inCanonical, "\(fx.name) vibObjInCanonical")
            }
        }
    }

    func testPhraseConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("phrase")
        XCTAssertEqual(fixtures.count, 2)
        for fx in fixtures {
            let ph = Phrase.fromJSON(fx.json["phraseJson"] ?? .object([:]),
                                     ratios: fx.contextRatios, fundamental: fx.contextFundamental)
            let got = ph.trajectoryGrid.flatMap { row in row.flatMap { $0.pitches.map(\.frequency) } }
            let want = (fx.expected["pitchFrequencies"]?.arrayValue ?? []).compactMap(\.doubleValue)
            assertRelativelyEqual(got, want, fx.tolerance, "\(fx.name) pitchFrequencies")
        }
    }

    /// Melodic pitches only: the silent second string that `ensureStringSynchronization`
    /// synthesises carries no melodic frequency (STRING-SYNC divergence).
    func testPieceConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("piece")
        XCTAssertEqual(fixtures.count, 5)
        for fx in fixtures {
            let doc = fx.json["pieceJson"] ?? .object([:])
            let piece = Piece.fromJSON(doc)
            let got = piece.phraseGrid.flatMap { phrases in
                phrases.flatMap { ph in
                    ph.trajectoryGrid.flatMap { row in
                        row.filter { $0.id != 12 }.flatMap { $0.pitches.map(\.frequency) }
                    }
                }
            }
            let want = (fx.expected["allPitchFrequencies"]?.arrayValue ?? []).compactMap(\.doubleValue)
            assertRelativelyEqual(got, want, fx.tolerance, "\(fx.name) allPitchFrequencies")
            if let f = fx.expected["fundamental"]?.doubleValue {
                XCTAssertEqual(piece.raga.fundamental, f, "\(fx.name) fundamental")
            }
            if let title = doc.string("title") {
                XCTAssertEqual(piece.toJSON()["title"]?.stringValue, title, "\(fx.name) title")
            }
        }
    }

    /// Every full document decodes → encodes → decodes to the same thing, and the second
    /// encoding is byte-identical to the first: the loader's healing is idempotent.
    func testRoundTripIsStable() throws {
        guard Contract.requireFixtures(self) else { return }
        var checked = 0
        for fx in try Contract.fixtures("piece") {
            let a = Piece.fromJSON(fx.json["pieceJson"] ?? .object([:]))
            let ja = a.toJSON()
            let b = Piece.fromJSON(ja)
            let jb = b.toJSON()
            XCTAssertEqual(ja.serialized(), jb.serialized(), "\(fx.name) piece encode is not stable")
            XCTAssertEqual(a, b, "\(fx.name) piece decode is not stable")
            checked += 1
        }
        for fx in try Contract.fixtures("phrase") {
            let doc = fx.json["phraseJson"] ?? .object([:])
            let a = Phrase.fromJSON(doc, ratios: fx.contextRatios, fundamental: fx.contextFundamental)
            let ja = a.toJSON()
            let b = Phrase.fromJSON(ja, ratios: fx.contextRatios, fundamental: fx.contextFundamental)
            let wireDurArraySum = (doc.doubles("durArray") ?? [1]).reduce(0, +)
            if abs(wireDurArraySum - 1) < 1e-9 {
                XCTAssertEqual(ja.serialized(), b.toJSON().serialized(), "\(fx.name) phrase encode is not stable")
                XCTAssertEqual(a, b, "\(fx.name) phrase decode is not stable")
            } else {
                // A durArray that is not proportional (legacy-embedded-raga-fallback carries
                // [1, 1] against durTot 2) rescales the trajectories on every decode in the
                // reference too (phrase.ts constructor, reference-inequality on durArray). Pin
                // the reference's one-decode result instead of stability.
                XCTAssertEqual(a.durTot ?? -1, (doc.double("durTot") ?? 0) * wireDurArraySum,
                               accuracy: 1e-9, "\(fx.name) rescaled durTot")
                XCTAssertNotEqual(a.durTot, b.durTot, "\(fx.name) is expected to rescale again")
            }
            checked += 1
        }
        for fx in try Contract.fixtures("trajectory") {
            guard let tj = fx.json["trajectoryJson"] else { continue }
            let a = Trajectory.fromJSON(tj, ratios: fx.contextRatios, fundamental: fx.contextFundamental)
            let ja = a.toJSON()
            let b = Trajectory.fromJSON(ja, ratios: fx.contextRatios, fundamental: fx.contextFundamental)
            XCTAssertEqual(ja.serialized(), b.toJSON().serialized(), "\(fx.name) trajectory encode is not stable")
            // PROP-6b: the wire carries a vibObj only on a vibrato, and then always the v2 shape.
            XCTAssertEqual(ja["vibObj"] != nil, a.id == 13, "\(fx.name) vibObj presence")
            if a.id == 13 {
                XCTAssertEqual(Set(ja["vibObj"]?.objectValue?.keys.map { $0 } ?? []),
                               ["rate", "extentStart", "extentEnd", "vertOffset", "phase"], "\(fx.name) vibObj keys")
            }
            checked += 1
        }
        for fx in try Contract.fixtures("raga") {
            guard let rj = fx.json["ragaJson"] else { continue }
            let a = Raga.fromJSON(rj)
            let ja = a.toJSON()
            XCTAssertEqual(ja.serialized(), Raga.fromJSON(ja).toJSON().serialized(), "\(fx.name) raga encode is not stable")
            checked += 1
        }
        for fx in try Contract.fixtures("meter") {
            guard let mj = fx.json["meterJson"] ?? fx.json["instance"] else { continue }
            let ja = Meter.fromJSON(mj).toJSON()
            XCTAssertEqual(ja.serialized(), Meter.fromJSON(ja).toJSON().serialized(), "\(fx.name) meter encode is not stable")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 10)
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
