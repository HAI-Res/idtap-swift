import XCTest
@testable import IDTAPCore

/// Proposed golden fixtures for idtap-contract, generated from the Swift model.
///
/// `Fixtures/contract-proposals/edit/*.json`: a piece before, an operation, and the
/// observables after (durations, phrase starts, per-string trajectory shapes and durations,
/// which pre-existing trajectory ids survive). `Fixtures/contract-proposals/raga/*.json`: the
/// rule-set / ratios count-mismatch cases RAGA-2 left open, in the raga entity's shape.
///
/// Run with `IDTAP_WRITE_PROPOSALS=1` to (re)write the files; without it the test checks that
/// the committed files are exactly what the model generates and that every edit fixture
/// replays to its expected block.
final class ContractProposalTests: XCTestCase {

    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }   // Tests/IDTAPCoreTests/<file> → repo root
        return url.appendingPathComponent("Fixtures/contract-proposals")
    }()
    static let write = ProcessInfo.processInfo.environment["IDTAP_WRITE_PROPOSALS"] == "1"

    // MARK: Deterministic piece

    /// Yaman, 240 Hz, sitar, two phrases with fixed ids. Main: bend S→P 1 | silent 0.5 |
    /// fixed P 1.5 ‖ krintin P,G 1 | fixed S 1. Second string: silent 3 ‖ fixed S' 2.
    static func basePiece() -> Piece {
        let raga = Raga(fundamental: 240)
        let r = raga.stratifiedRatios
        func p(_ s: Int, _ o: Int = 0) -> Pitch { Pitch(swara: s, oct: o, fundamental: 240, ratios: r) }
        let t0 = Trajectory(id: 1, pitches: [p(0), p(4)], durTot: 1, uniqueId: "t0")
        let t1 = Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 240, uniqueId: "t1")
        let t2 = Trajectory(id: 0, pitches: [p(4)], durTot: 1.5, uniqueId: "t2")
        let j0 = Trajectory(id: 12, pitches: [], durTot: 3, fundID12: 240, uniqueId: "j0")
        var ph0 = Phrase(chikaris: ["1.00": Chikari(fundamental: 240, uniqueId: "c0")], raga: raga,
                         trajectoryGrid: [[t0, t1, t2], [j0]], uniqueId: "p0")
        ph0.isSectionStart = true
        let t3 = Trajectory(id: 7, pitches: [p(4), p(2)], durTot: 1, uniqueId: "t3")
        let t4 = Trajectory(id: 0, pitches: [p(0)], durTot: 1, uniqueId: "t4")
        let j1 = Trajectory(id: 0, pitches: [p(0, 1)], durTot: 2, uniqueId: "j1")
        let ph1 = Phrase(raga: raga, trajectoryGrid: [[t3, t4], [j1]], uniqueId: "p1")
        let date = WireDate.parse(string: "2026-01-01T00:00:00.000Z")!
        return Piece(phrases: [ph0, ph1], raga: raga, title: "Contract Edit Fixture", dateCreated: date,
                     dateModified: date, location: "Santa Cruz", id: "fixture000000000000000000",
                     instrumentation: [.sitar])
    }

    struct EditCase {
        let name: String
        let description: String
        let operation: JSONValue
        let apply: (inout Piece) throws -> Void
    }

    static let editCases: [EditCase] = [
        EditCase(name: "delete-trajectory-merges-silence",
                 description: "deleteTrajs on the bend (track 0, phrase 0, main string, index 0): it becomes silence of the same length and merges with the silence after it.",
                 operation: .object(["op": .string("deleteTrajectories"), "locations": .array([.object(["track": 0, "phraseIdx": 0, "stringIdx": 0, "trajIdx": 0])])]),
                 apply: { try $0.deleteTrajectory(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)) }),
        EditCase(name: "insert-silent-left-carves-the-start",
                 description: "insertSilentTrajLeft on the bend with the default 0.1 s: 0.1 s of silence before it, the bend 0.9 s, the piece unchanged in length.",
                 operation: .object(["op": .string("insertSilentTrajectoryLeft"), "location": .object(["track": 0, "phraseIdx": 0, "stringIdx": 0, "trajIdx": 0]), "duration": 0.1]),
                 apply: { try $0.insertSilentTrajectoryLeft(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)) }),
        EditCase(name: "insert-fixed-right-takes-the-last-pitch",
                 description: "insertFixedTrajRight on the bend: a 0.1 s fixed trajectory on P follows it with no articulations; the bend keeps its pluck.",
                 operation: .object(["op": .string("insertFixedTrajectoryRight"), "location": .object(["track": 0, "phraseIdx": 0, "stringIdx": 0, "trajIdx": 0]), "duration": 0.1]),
                 apply: { try $0.insertFixedTrajectoryRight(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)) }),
        EditCase(name: "phrase-division-inside-silence",
                 description: "insertNewPhraseDiv at 1.2 s, inside phrase 0's silence: the silence splits at the exact time on both strings, chikari at 1.0 stays with phrase 0, the new phrase is not a section start.",
                 operation: .object(["op": .string("insertPhraseDivision"), "track": 0, "phraseIdx": 0, "time": 1.2]),
                 apply: { try $0.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.2) }),
        EditCase(name: "phrase-division-snaps-to-trajectory-end",
                 description: "insertNewPhraseDiv at 3.9 s inside phrase 1's fixed S: snaps to the nearer trajectory end (4.0); the second string's S' (3-5) is split 1 s / 1 s.",
                 operation: .object(["op": .string("insertPhraseDivision"), "track": 0, "phraseIdx": 1, "time": 3.9]),
                 apply: { try $0.insertPhraseDivision(track: 0, phraseIdx: 1, at: 3.9) }),
        EditCase(name: "delete-phrase-division-merges",
                 description: "deletePhraseDiv of phrase 1: its trajectories append to phrase 0 on both strings; the chikari keys are re-based by phrase 0's duration.",
                 operation: .object(["op": .string("deletePhraseDivision"), "track": 0, "phraseIdx": 1]),
                 apply: { try $0.deletePhraseDivision(track: 0, phraseIdx: 1) }),
        EditCase(name: "drag-dot-inner-reshapes-durarray",
                 description: "dragDot on the krintin's inner dot (dot 1 of phrase 1 trajectory 0) from 3.2 s to 3.5 s at G: durArray becomes [0.5, 0.5], the hammer-off re-keys to '0.5', pitch 1 becomes G.",
                 operation: .object(["op": .string("moveDragDot"), "location": .object(["track": 0, "phraseIdx": 1, "stringIdx": 0, "trajIdx": 0]), "dot": 1, "time": 3.5, "logFreq": .number(log2(240 * pow(2, 4.0 / 12)))]),
                 apply: { try $0.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0), dot: 1, time: 3.5, logFreq: log2(240 * pow(2, 4.0 / 12))) }),
        EditCase(name: "drag-dot-end-moves-the-boundary",
                 description: "dragDot on the krintin's last dot from 4.0 s to 4.3 s: the krintin grows to 1.3 s (last segment absorbs it), the fixed S shrinks to 0.7 s, the phrase keeps 2 s.",
                 operation: .object(["op": .string("moveDragDot"), "location": .object(["track": 0, "phraseIdx": 1, "stringIdx": 0, "trajIdx": 0]), "dot": 2, "time": 4.3, "logFreq": .number(log2(240 * pow(2, 4.0 / 12)))]),
                 apply: { try $0.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0), dot: 2, time: 4.3, logFreq: log2(240 * pow(2, 4.0 / 12))) }),
    ]

    /// What an implementation must agree on after the edit (ids of created trajectories are
    /// implementation-specific and therefore not pinned).
    static func observables(_ p: Piece) -> JSONValue {
        func round(_ x: Double) -> JSONValue { .number((x * 1e9).rounded() / 1e9) }
        let phrases = p.phraseGrid[0].map { ph -> JSONValue in
            .object([
                "durTot": round(ph.durTot ?? 0),
                "isSectionStart": .bool(ph.isSectionStart == true),
                "chikariKeys": .strings(ph.chikaris.keys.sorted()),
                "strings": .array(ph.trajectoryGrid.map { string in
                    .array(string.map { t in
                        var o: [String: JSONValue] = ["id": .number(Double(t.id)), "durTot": round(t.durTot)]
                        if let da = t.durArray { o["durArray"] = .array(da.map(round)) }
                        if t.id != 12 { o["pitchFrequencies"] = .array(t.pitches.map { round($0.frequency) }) }
                        o["articulations"] = .object(Dictionary(uniqueKeysWithValues: t.articulations.map { ($0.key, JSONValue.string($0.value.name)) }))
                        return .object(o)
                    })
                }),
            ])
        }
        let survivors = p.phraseGrid[0].flatMap { $0.trajectoryGrid.flatMap { $0.map(\.uniqueId) } }.filter { !$0.contains("-") }
        return .object([
            "durTot": round(p.durTot ?? 0),
            "phraseStarts": .array(p.phraseGrid[0].map { round($0.startTime ?? 0) }),
            "phrases": .array(phrases),
            "survivingTrajectoryIds": .strings(survivors),
        ])
    }

    static func editFixture(_ c: EditCase) throws -> JSONValue {
        let before = basePiece()
        var after = before
        try c.apply(&after)
        return .object([
            "name": .string(c.name),
            "description": .string(c.description),
            "scenario": .string("edit"),
            "pieceJson": before.toJSON(),
            "operation": c.operation,
            "expected": observables(after),
            "tolerance": .object(["rel": .number(1e-9)]),
        ])
    }

    // MARK: Raga count-mismatch fixtures (RAGA-2)

    struct RagaCase { let name: String; let description: String; let ragaJson: JSONValue }

    /// A document saved while the ratios and the rule set agreed (so `tuning` was synced from
    /// the stored ratios), then re-ruled without a re-save: the stored ratios and the tuning
    /// carry the just values, the rule set no longer matches their count.
    static func yamanRagaJSON(ruleSet: [SwaraRule], ratios: [Double]) -> JSONValue {
        let synced = Raga(fundamental: 240, ratios: ratios)        // Yaman rules: counts match
        var obj = synced.toJSON().objectValue!
        obj["ruleSet"] = Raga(fundamental: 240, ruleSet: ruleSet).toJSON()["ruleSet"]!
        obj["ratios"] = .numbers(ratios)
        return .object(obj)
    }

    static let ragaCases: [RagaCase] = {
        var moreRules = Raga.yamanRuleSet
        moreRules[1] = .variants(lowered: true, raised: true)     // komal re added: 8 pitches
        var fewerRules = Raga.yamanRuleSet
        fewerRules[4] = .single(false)                            // pa removed: 6 pitches
        let justYaman: [Double] = [1, 1.125, 1.25, 1.40625, 1.5, 1.6875, 1.875]
        return [
            RagaCase(name: "ruleset-mismatch-more-rules-than-ratios",
                     description: "Yaman just-intonation ratios (7) stored with a rule set that has gained komal re (8 pitches). RAGA-2 canonical: the stored ratios are NOT regenerated; the count mismatch makes stratifiedRatios fall back to `tuning`, which carries the stored just ratios for every present degree and the tuning's own value (12-TET here) for the new one.",
                     ragaJson: yamanRagaJSON(ruleSet: moreRules, ratios: justYaman)),
            RagaCase(name: "ruleset-mismatch-fewer-rules-than-ratios",
                     description: "Yaman just-intonation ratios (7) stored with a rule set that lost pa (6 pitches). Count mismatch: stratifiedRatios comes from `tuning`; pa's tuning is still served (a pitch that says swara 4 keeps its frequency) even though the rule set no longer lists it.",
                     ragaJson: yamanRagaJSON(ruleSet: fewerRules, ratios: justYaman)),
        ]
    }()

    static func ragaFixture(_ c: RagaCase) -> JSONValue {
        let raga = Raga.fromJSON(c.ragaJson)
        return .object([
            "name": .string(c.name),
            "description": .string(c.description),
            "scenario": .string("stripped"),
            "ragaJson": c.ragaJson,
            "expected": .object([
                "fundamental": .number(raga.fundamental),
                "stratifiedRatios": .array(raga.stratifiedRatios.map(\.json)),
                "ratiosPreserved": .numbers(raga.ratios),
                "ruleSetNumPitches": .number(Double(raga.ruleSetNumPitches)),
            ]),
            "tolerance": .object(["rel": .number(1e-9)]),
        ])
    }

    // MARK: The test

    func testProposalFixturesAreCurrentAndReplay() throws {
        let fm = FileManager.default
        var generated: [(URL, JSONValue)] = []
        for c in Self.editCases { generated.append((Self.root.appendingPathComponent("edit/\(c.name).json"), try Self.editFixture(c))) }
        for c in Self.ragaCases { generated.append((Self.root.appendingPathComponent("raga/\(c.name).json"), Self.ragaFixture(c))) }
        let editIndex: JSONValue = .object(["entity": .string("edit"), "fixtures": .array(Self.editCases.map { .object(["name": .string($0.name), "scenario": .string("edit"), "description": .string($0.description)]) })])
        let ragaIndex: JSONValue = .object(["entity": .string("raga"), "fixtures": .array(Self.ragaCases.map { .object(["name": .string($0.name), "scenario": .string("stripped"), "description": .string($0.description)]) })])
        generated.append((Self.root.appendingPathComponent("edit/index.json"), editIndex))
        generated.append((Self.root.appendingPathComponent("raga/index.json"), ragaIndex))

        if Self.write {
            for (url, json) in generated {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (json.serialized(pretty: true) + "\n").write(to: url, atomically: true, encoding: .utf8)
            }
        }
        for (url, json) in generated {
            let onDisk = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(onDisk, json.serialized(pretty: true) + "\n", "\(url.lastPathComponent) is stale: run with IDTAP_WRITE_PROPOSALS=1")
        }

        // Replay every committed edit fixture from its JSON, as another implementation would.
        for c in Self.editCases {
            let fx = try JSONValue.parse(Data(contentsOf: Self.root.appendingPathComponent("edit/\(c.name).json")))
            var piece = Piece.fromJSON(fx["pieceJson"]!)
            try c.apply(&piece)
            XCTAssertEqual(Self.observables(piece).serialized(), fx["expected"]!.serialized(), c.name)
            XCTAssertEqual(piece.validate(), [], c.name)
        }
        // And the raga fixtures pin the mismatch guard.
        for c in Self.ragaCases {
            let fx = try JSONValue.parse(Data(contentsOf: Self.root.appendingPathComponent("raga/\(c.name).json")))
            let raga = Raga.fromJSON(fx["ragaJson"]!)
            XCTAssertEqual(raga.stratifiedRatios.flatMap(\.flattened), flattenNumbers(fx["expected"]?["stratifiedRatios"]), c.name)
            XCTAssertEqual(raga.ratios, fx["expected"]?.doubles("ratiosPreserved"), "\(c.name): stored ratios preserved")
        }
        let more = Raga.fromJSON(Self.ragaCases[0].ragaJson)
        XCTAssertEqual(more.stratifiedRatios[2], .pair([pow(2, 3.0 / 12), 1.25]), "just ga kept through the mismatch")
        XCTAssertEqual(more.stratifiedRatios[1], .pair([pow(2, 1.0 / 12), 1.125]), "new komal re from the tuning, just shuddh re kept")
        let fewer = Raga.fromJSON(Self.ragaCases[1].ragaJson)
        XCTAssertEqual(fewer.stratifiedRatios[4], .scalar(1.5), "pa's just tuning still served without the rule")
        XCTAssertEqual(fewer.ratios.count, 7)
        XCTAssertEqual(fewer.ruleSetNumPitches, 6)
    }
}
