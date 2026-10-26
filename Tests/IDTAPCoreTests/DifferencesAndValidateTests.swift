import XCTest
@testable import IDTAPCore

final class DifferencesTests: XCTestCase {
    func testIdenticalPiecesHaveNoDifferences() throws {
        let p = EditFixtures.sitarPiece()
        XCTAssertEqual(p.summaryOfDifferences(from: p), [])
        XCTAssertEqual(Piece.fromJSON(p.toJSON()).summaryOfDifferences(from: p), [], "a reload is not a change")
        // The performance piece too (real-sized).
        let big = PerformanceTests.syntheticPiece()
        XCTAssertEqual(Piece.fromJSON(big.toJSON()).summaryOfDifferences(from: big), [])
    }

    func testEditsAreNamedByTrackPhraseAndKind() throws {
        let base = EditFixtures.sitarPiece()
        var p = base
        p.title = "Retitled"
        try p.setSaFrequency(250)
        try p.moveDragDot(at: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0), dot: 1, time: 3.5, logFreq: EditFixtures.pitch(2).logFreq)
        try p.insertChikari(track: 0, phraseIdx: 0, at: 0.5)
        try p.setPhraseCategory(track: 0, phraseIdx: 0, .phrase, "Mohra", true)
        try p.setSectionStart(track: 0, phraseIdx: 1, true)
        try p.addMeter(Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1))
        let diff = p.summaryOfDifferences(from: base)
        XCTAssertTrue(diff.contains("title: untitled → Retitled"), "\(diff)")
        XCTAssertTrue(diff.contains("fundamental: 240.0 → 250.0"), "\(diff)")
        XCTAssertTrue(diff.contains { $0.hasPrefix("track 0 phrase 2 (at 3.00 s): trajectories") }, "\(diff)")
        XCTAssertTrue(diff.contains { $0.hasPrefix("track 0 phrase 1 (at 0.00 s):") && $0.contains("chikaris") && $0.contains("categorisation") }, "\(diff)")
        XCTAssertTrue(diff.contains { $0.contains("now starts a section") }, "\(diff)")
        XCTAssertTrue(diff.contains("meter at 0.0 s added"), "\(diff)")
        XCTAssertTrue(diff.contains("section categorisations changed"), "\(diff)")
        // The reverse direction reads the other way.
        let back = base.summaryOfDifferences(from: p)
        XCTAssertTrue(back.contains("title: Retitled → untitled"))
        XCTAssertTrue(back.contains("meter at 0.0 s removed"))
    }

    func testStructuralChanges() throws {
        let base = EditFixtures.sitarPiece()
        var p = base
        try p.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.6)
        var diff = p.summaryOfDifferences(from: base)
        XCTAssertTrue(diff.contains("track 0: 2 → 3 phrases"), "\(diff)")
        XCTAssertTrue(diff.contains { $0.hasPrefix("track 0 phrase 2 (at 1.50 s) added") }, "\(diff)")
        XCTAssertTrue(diff.contains { $0.hasPrefix("track 0 phrase 1 (at 0.00 s): duration 3.00 s → 1.50 s") }, "\(diff)")
        // A second-string edit is named as such; a raga rule and a meter tweak too.
        var q = base
        try q.deleteTrajectory(at: TrajectoryLocation(track: 0, phraseIdx: 1, stringIdx: 1, trajIdx: 0))
        try q.setRagaRule(swara: 1, lowered: true, present: true)
        try q.addMeter(Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1))
        var r = q
        try r.meters[0].adjustTempo(120)
        diff = r.summaryOfDifferences(from: q)
        XCTAssertEqual(diff, ["meter at 0.0 s: tempo 60.0 → 120.0, pulses moved"])
        diff = q.summaryOfDifferences(from: base)
        XCTAssertTrue(diff.contains { $0.contains("string 2 trajectories") }, "\(diff)")
        XCTAssertTrue(diff.contains("raga rule set changed (SRGMPDN → SrRGMPDN)"), "\(diff)")
        XCTAssertTrue(diff.contains("raga tuning changed"), "\(diff)")
    }
}

final class ValidateTests: XCTestCase {
    func testHealthyPiecesValidate() throws {
        XCTAssertEqual(EditFixtures.sitarPiece().validate(), [])
        XCTAssertEqual(EditFixtures.vocalPiece().validate(), [])
        XCTAssertEqual(PerformanceTests.syntheticPiece().validate(), [])
        var p = EditFixtures.sitarPiece()
        try p.createGroup(track: 0, phraseIdx: 1, trajIdxs: [0, 1])
        try p.insertPhraseDivision(track: 0, phraseIdx: 0, at: 1.2)
        try p.addMeter(Meter.fromTala("Tintal", startTime: 0, tempo: 120, repetitions: 1)!)
        let aid = try p.createAssemblage(track: 0, name: "a")
        try p.addPhrase(toAssemblage: aid, phraseId: p.phraseGrid[0][1].uniqueId)
        XCTAssertEqual(p.validate(), [])
        XCTAssertTrue(p.isValid)
        // The contract fixtures are synthetic and reuse uniqueIds ("phr", "t0" on both strings)
        // on purpose; apart from that class of report they must validate.
        if Contract.isPresent {
            for fx in try Contract.fixtures("piece") {
                let problems = Piece.fromJSON(fx.json["pieceJson"] ?? .object([:])).validate().filter { !$0.contains("duplicate") }
                XCTAssertEqual(problems, [], fx.name)
            }
        }
    }

    func testProblemsAreReported() throws {
        var p = EditFixtures.sitarPiece()
        // Break things by hand.
        p.phraseGrid[0][0].trajectories[0].durTot = 5                  // phrase durTot / starts no longer match
        p.phraseGrid[0][0].trajectoryGrid[1][0].durTot = 0.5             // second string no longer spans the phrase
        p.phraseGrid[0][1].trajectories[1].uniqueId = p.phraseGrid[0][1].trajectories[0].uniqueId   // duplicate id
        p.phraseGrid[0][1].groupsGrid[0].append(Group(trajectoryUniqueIds: ["ghost", "ghost2"], trajectoryNums: [0, 5]))
        p.phraseGrid[0][1].chikaris["abc"] = Chikari(fundamental: 240)
        p.meters = [Meter(hierarchy: [.count(4)], startTime: 0, tempo: 60, repetitions: 1),
                    Meter(hierarchy: [.count(4)], startTime: 1, tempo: 60, repetitions: 1)]
        p.assemblageDescriptors = [.object(["id": .string("x"), "name": .string("bad"), "strands": .array([]), "loosePhraseIDs": .strings(["nope"])])]
        p.phraseGrid[0][1].isSectionStart = true                         // without a categorisation entry
        let problems = p.validate()
        XCTAssertFalse(p.isValid)
        func has(_ needle: String) { XCTAssertTrue(problems.contains { $0.contains(needle) }, "expected '\(needle)' in \(problems)") }
        has("durTot")
        has("second string spans")
        has("duplicate trajectory uniqueId")
        has("not adjacent")
        has("is not on the main string")
        has("chikari key 'abc'")
        has("meters 0 and 1 overlap")
        has("assemblage bad names a phrase that does not exist")
        // A section without its categorisation row is not a problem: the loader pads it, and
        // real documents carry extra rows too (the web appends them).
        XCTAssertFalse(problems.contains { $0.contains("section categorisations") }, "\(problems)")
        // settleAfterEdit repairs the timing problems but not the identity ones.
        p.settleAfterEdit()
        let after = p.validate()
        XCTAssertFalse(after.contains { $0.contains("startTime") })
        XCTAssertTrue(after.contains { $0.contains("duplicate trajectory uniqueId") })
    }
}
