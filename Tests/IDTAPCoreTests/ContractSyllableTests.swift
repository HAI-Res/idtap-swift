import XCTest
@testable import IDTAPCore

/// Contract 0.3.0 conformance: PROP-7 `system`, PROP-8 the syllable tier, PROP-9 phoneme
/// packs. The adapter follows idtap-contract `conformance/README.md` ("Syllable tier, system,
/// packs"): one branch per fixture `kind`, asserting against `expected`. Where a kind is an
/// edit (rehome), the edit is also made with this port's own editing code, not only with the
/// reference's `rehome(before, after)`.
final class ContractSyllableTests: XCTestCase {

    // MARK: Helpers

    static func grid(_ g: [[[Syllable]]]) -> JSONValue {
        .array(g.map { .array($0.map { .array($0.map { $0.toJSON() }) }) })
    }

    /// `syllable_grid(heal_piece(piece))`: null where the phrase has no key.
    static func grid(_ g: [[[Syllable]?]]) -> JSONValue {
        .array(g.map { .array($0.map { $0.map { .array($0.map { $0.toJSON() }) } ?? .null }) })
    }

    /// conformance `legacy_of_traj` over a serialized trajectory.
    static func legacy(ofWire t: JSONValue) -> JSONValue {
        var o: [String: JSONValue] = [:]
        for k in LegacyFields.wireFields { if let v = t[k], !v.isNull { o[k] = v } }
        for (key, name) in [("0.00", "art0"), ("1.00", "art1")] {
            let a = t["articulations"]?[key]
            o[name] = (a?["name"]?.stringValue == "consonant") ? a! : .null
        }
        return .object(o)
    }

    /// `{uid: legacy}` for every row-0 trajectory of a serialized piece.
    static func legacyByUid(_ piece: JSONValue) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for track in piece["phraseGrid"]?.arrayValue ?? [] {
            for ph in track.arrayValue ?? [] {
                for t in ph["trajectoryGrid"]?.arrayValue?.first?.arrayValue ?? [] {
                    out[t["uniqueId"]?.stringValue ?? ""] = legacy(ofWire: t)
                }
            }
        }
        return out
    }

    static func codes(_ v: [SyllableViolation]) -> [String] { v.map(\.code).sorted() }

    static func strings(_ v: JSONValue?) -> [String] { (v?.arrayValue ?? []).compactMap(\.stringValue) }

    /// Every kind except invariants/guard carries the guard and the violations of the loaded
    /// (or edited) piece.
    /// `asLoaded`: read the load report, i.e. the document as stored (the guard reads stored
    /// legacy fields; after a load the model holds their projection). Otherwise evaluate the
    /// model as it is now (after an edit, which re-projects).
    func assertGuardAndViolations(_ piece: Piece, _ e: JSONValue, _ name: String, asLoaded: Bool,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let r = piece.loadReport
        let g = asLoaded ? (r.legacySafe, r.legacySafeReasons) : piece.legacySafe()
        XCTAssertEqual(g.0, e["legacySafe"]?.boolValue, "\(name) legacySafe", file: file, line: line)
        XCTAssertEqual(g.1, Self.strings(e["legacySafeReasons"]), "\(name) legacySafeReasons", file: file, line: line)
        let v = asLoaded ? (r.errors, r.warnings) : piece.checkSyllableInvariants()
        XCTAssertEqual(Self.codes(v.0), Self.strings(e["violations"]), "\(name) violations", file: file, line: line)
        XCTAssertEqual(Self.codes(v.1), Self.strings(e["warnings"]), "\(name) warnings", file: file, line: line)
        if asLoaded {
            // The invariants do not depend on the projection, so the live check agrees.
            XCTAssertEqual(Self.codes(piece.checkSyllableInvariants().errors), Self.strings(e["violations"]),
                           "\(name) live violations", file: file, line: line)
        }
    }

    /// Only the trajectories the input had: a save also writes the silence that pads a
    /// shorter track to the piece's length (as today's save does).
    static func restricted(_ out: [String: JSONValue], to input: [String: JSONValue]) -> [String: JSONValue] {
        out.filter { input[$0.key] != nil }
    }

    // MARK: Packs

    func testBundledPacksAreTheContractsByteForByte() throws {
        guard Contract.requireFixtures(self) else { return }
        let dir = Contract.directory.appendingPathComponent("packs")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertEqual(names, ["hindi-urdu.json", "jyutping.json", "kurmanji.json"])
        for name in names {
            let id = String(name.dropLast(5))
            let want = try Data(contentsOf: dir.appendingPathComponent(name))
            XCTAssertEqual(PhonemePack.bundledData(id), want, "Sources/IDTAPCore/Packs/\(name) differs from the contract's; copy it again")
            XCTAssertEqual(PhonemePack.named(id)?.id, id)
        }
    }

    // MARK: Syllable fixtures

    func testSyllableConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("syllable")
        XCTAssertGreaterThanOrEqual(fixtures.count, 10)
        var kinds: Set<String> = []
        for fx in fixtures {
            let kind = fx.json["kind"]?.stringValue ?? ""
            kinds.insert(kind)
            let e = fx.expected
            switch kind {
            case "heal": try checkHeal(fx, e)
            case "project": try checkProject(fx, e)
            case "rehome": try checkRehome(fx, e)
            case "invariants":
                for c in fx.json["cases"]?.arrayValue ?? [] {
                    let name = "\(fx.name)/\(c["name"]?.stringValue ?? "")"
                    let piece = Piece.fromJSON(c["pieceJson"] ?? .object([:]))
                    XCTAssertEqual(Self.codes(piece.loadReport.errors), Self.strings(c["expected"]?["violations"]), name)
                    XCTAssertEqual(Self.codes(piece.loadReport.warnings), Self.strings(c["expected"]?["warnings"]), name)
                }
            case "guard":
                for c in fx.json["cases"]?.arrayValue ?? [] {
                    let name = "\(fx.name)/\(c["name"]?.stringValue ?? "")"
                    let piece = Piece.fromJSON(c["pieceJson"] ?? .object([:]))
                    XCTAssertEqual(piece.loadReport.legacySafe, c["expected"]?["legacySafe"]?.boolValue, name)
                    XCTAssertEqual(piece.loadReport.legacySafeReasons, Self.strings(c["expected"]?["legacySafeReasons"]), name)
                }
            default:
                XCTFail("\(fx.name): unknown kind \(kind)")
            }
        }
        XCTAssertEqual(kinds, ["heal", "project", "rehome", "invariants", "guard"])
    }

    private func checkHeal(_ fx: Contract.Fixture, _ e: JSONValue) throws {
        let doc = fx.json["pieceJson"] ?? .object([:])
        let piece = Piece.fromJSON(doc)
        XCTAssertEqual(Self.grid(piece.healedSyllableGrid()), e["syllables"], "\(fx.name) syllables")
        assertGuardAndViolations(piece, e, fx.name, asLoaded: true)

        // The same piece with the tier on (what a flag-on load persists), saved for real.
        var tier = piece
        tier.persistHealedSyllables()
        let saved = tier.toJSON()
        let out = Self.legacyByUid(saved)
        if e["legacyRoundTrip"]?.boolValue == true {
            let input = Self.legacyByUid(doc)
            XCTAssertEqual(Self.restricted(out, to: input), input, "\(fx.name): heal -> project -> save must give back every legacy field")
            for (uid, l) in out where input[uid] == nil {
                XCTAssertEqual(l, LegacyFields().toJSON(), "\(fx.name): padding \(uid) carries no phonemes")
            }
            // And with the flag off (no system): a save is today's save, byte for byte the same
            // legacy fields, and no phrase gains a `syllables` key.
            let flagOff = piece.toJSON()
            XCTAssertEqual(Self.restricted(Self.legacyByUid(flagOff), to: input), input, "\(fx.name) flag-off save")
            let keys = (flagOff["phraseGrid"]?.arrayValue ?? []).flatMap { ($0.arrayValue ?? []).map { $0["syllables"] != nil } }
            XCTAssertFalse(keys.contains(true), "\(fx.name): flag off, a phrase that arrived without syllables leaves without")
        }
        for (uid, want) in e["legacyAfterProjection"]?.objectValue ?? [:] {
            XCTAssertEqual(piece.projection()[uid]?.toJSON(), want, "\(fx.name) legacyAfterProjection[\(uid)]")
            XCTAssertEqual(out[uid], want, "\(fx.name) saved legacy[\(uid)]")
        }
        // Persisted and reloaded, the tier is what was healed.
        let reloaded = Piece.fromJSON(try JSONValue.parse(saved.serializedData()))
        XCTAssertEqual(Self.grid(reloaded.healedSyllableGrid()), e["syllables"], "\(fx.name) after a save")
    }

    private func checkProject(_ fx: Contract.Fixture, _ e: JSONValue) throws {
        let piece = Piece.fromJSON(fx.json["pieceJson"] ?? .object([:]))
        let saved = piece.toJSON()
        let out = Self.legacyByUid(saved)
        for (uid, want) in e["legacy"]?.objectValue ?? [:] {
            XCTAssertEqual(out[uid], want, "\(fx.name) legacy[\(uid)]")
            XCTAssertEqual(piece.projection()[uid]?.toJSON(), want, "\(fx.name) projection[\(uid)]")
        }
        XCTAssertEqual(out.count, e["legacy"]?.objectValue?.count, "\(fx.name) trajectory count")
        XCTAssertEqual(piece.derivedIPA().map { $0.map(JSONValue.string) ?? .null }, e["derivedIpa"]?.arrayValue,
                       "\(fx.name) derivedIpa")
        if let nine = e["nineTone"]?.arrayValue, let pack = piece.pack {
            let got = piece.effectiveSyllableGrid().flatMap { $0.flatMap { $0.map { pack.derivedTone($0) } } }
            XCTAssertEqual(got.map { $0.map(JSONValue.string) ?? .null }, nine, "\(fx.name) nineTone")
        }
        if let applied = e["appliedArticulations"]?.objectValue {
            var arts: [String: JSONValue] = [:]
            for track in saved["phraseGrid"]?.arrayValue ?? [] {
                for ph in track.arrayValue ?? [] {
                    for t in ph["trajectoryGrid"]?.arrayValue?.first?.arrayValue ?? [] {
                        arts[t["uniqueId"]?.stringValue ?? ""] = t.objectValue?["articulations"] ?? .null
                    }
                }
            }
            // uid -> key -> articulation: only the keys the tier writes (the rest is ART-1)
            for (uid, keys) in applied {
                for (key, want) in keys.objectValue ?? [:] {
                    XCTAssertEqual(arts[uid]?.objectValue?[key], want, "\(fx.name) appliedArticulations[\(uid)][\(key)]")
                }
            }
        }
        assertGuardAndViolations(piece, e, fx.name, asLoaded: true)
        // Every stored syllable goes back out exactly as it came.
        let reloaded = Piece.fromJSON(try JSONValue.parse(saved.serializedData()))
        XCTAssertEqual(reloaded.effectiveSyllableGrid(), piece.effectiveSyllableGrid(), "\(fx.name) tier round trip")
    }

    private func checkRehome(_ fx: Contract.Fixture, _ e: JSONValue) throws {
        let before = Piece.fromJSON(fx.json["pieceJson"] ?? .object([:]))
        let wantDropped = Self.strings(e["dropped"])

        // 1. The reference operation: rehome(before, after).
        var out = Piece.fromJSON(fx.json["pieceAfterEdit"] ?? .object([:]))
        let dropped = out.rehomeSyllables(from: before)
        out.applySyllableProjection()
        XCTAssertEqual(Self.grid(out.healedSyllableGrid()), e["syllables"], "\(fx.name) syllables")
        XCTAssertEqual(dropped, wantDropped, "\(fx.name) dropped")
        if e["legacyUnchanged"]?.boolValue == true {
            XCTAssertEqual(out.projection(), before.projection(), "\(fx.name) legacy unchanged")
        }
        assertGuardAndViolations(out, e, fx.name, asLoaded: false)

        // 2. The same edit made with this port's own phrase-division code.
        let afterTrack = fx.json["pieceAfterEdit"]?["phraseGrid"]?.arrayValue?.first?.arrayValue ?? []
        let afterCount = afterTrack.count
        var edited = before
        if afterCount < before.phraseGrid[0].count {
            try edited.deletePhraseDivision(track: 0, phraseIdx: 1)
        } else {
            let at = afterTrack.count > 1 ? (afterTrack[1]["startTime"]?.doubleValue ?? 0) : 0
            try edited.insertPhraseDivision(track: 0, phraseIdx: 0, at: at)
        }
        XCTAssertEqual(Self.grid(edited.healedSyllableGrid()), e["syllables"], "\(fx.name) via the editor")
        XCTAssertEqual(Self.legacyByUid(edited.toJSON()), Self.legacyByUid(before.toJSON()), "\(fx.name) editor legacy unchanged")
        assertGuardAndViolations(edited, e, "\(fx.name) via the editor", asLoaded: false)
    }

    // MARK: System fixtures

    func testSystemConformance() throws {
        guard Contract.requireFixtures(self) else { return }
        let fixtures = try Contract.fixtures("system")
        XCTAssertEqual(fixtures.count, 4)
        for fx in fixtures {
            let doc = fx.json["pieceJson"] ?? .object([:])
            let piece = Piece.fromJSON(doc)
            let e = fx.expected
            XCTAssertEqual(JSONValue.object(piece.resolvedSystem), e["resolved"], "\(fx.name) resolved")
            XCTAssertEqual(piece.pack?.id, e["pack"]?.stringValue, "\(fx.name) pack")
            XCTAssertEqual(piece.syllableTierEnabled, e["syllableUi"]?.boolValue, "\(fx.name) syllableUi")
            XCTAssertEqual(Self.codes(piece.loadReport.errors), Self.strings(e["violations"]), "\(fx.name) violations")
            if let ipa = e["derivedIpa"]?.arrayValue, let pack = piece.pack {
                let got = piece.effectiveSyllables(track: 0)[0].map { pack.deriveIPA($0).map(JSONValue.string) ?? .null }
                XCTAssertEqual(got, ipa, "\(fx.name) derivedIpa")
            }
            // system goes back out verbatim, unknown components included; absent stays absent.
            let saved = piece.toJSON()
            XCTAssertEqual(saved["system"], doc["system"], "\(fx.name) system round trip")
            XCTAssertEqual(saved["lyricsText"], doc["lyricsText"], "\(fx.name) lyricsText round trip")
        }
    }
}
