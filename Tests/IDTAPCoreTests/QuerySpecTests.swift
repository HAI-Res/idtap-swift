import XCTest
@testable import IDTAPCore

/// The Analyzer window's query settings (#20) give the same answers as `Query.multiple`.
final class QuerySpecTests: XCTestCase {
    private func p(_ s: Int, _ o: Int = 0) -> Pitch { EditFixtures.pitch(s, o) }

    /// As QueryTests: phrase 0 = bend S→P, silence, fixed P (Alap/Jor); phrase 1 = krintin P/G,
    /// fixed S (Composition/Tintal, labelled Jhala), the krintin + S grouped.
    private func piece() throws -> Piece {
        var piece = EditFixtures.sitarPiece()
        try piece.setSectionStart(track: 0, phraseIdx: 1, true)
        try piece.setSectionTopLevel(track: 0, sectionIdx: 0, "Alap")
        try piece.setSectionChoice(track: 0, sectionIdx: 0, group: "Alap", choice: "Jor")
        try piece.setSectionTopLevel(track: 0, sectionIdx: 1, "Composition")
        try piece.setSectionChoice(track: 0, sectionIdx: 1, group: "Tala", choice: "Tintal")
        try piece.createGroup(track: 0, phraseIdx: 1, trajIdxs: [0, 1])
        var cat = piece.phraseGrid[0][1].categorizationGrid[0].objectValue!
        var ph = cat["Phrase"]!.objectValue!; ph["Jhala"] = .bool(true); cat["Phrase"] = .object(ph)
        piece.phraseGrid[0][1].categorizationGrid[0] = .object(cat)
        return piece
    }

    private func row(_ configure: (inout QueryRowSpec) -> Void) -> QueryRowSpec {
        var r = QueryRowSpec(); configure(&r); return r
    }

    func testEveryAndSomeMatchQueryMultiple() throws {
        let piece = try piece()
        let fixed = row { $0.category = .trajectoryID; $0.trajectoryID = 0 }      // both phrases
        let ga = row { $0.category = .pitch; $0.pitch = QueryPitch(swara: 2) }    // phrase 2
        let bend = row { $0.category = .trajectoryID; $0.trajectoryID = 1 }       // phrase 1
        var s = QuerySetSpec()
        s.rows = [fixed, ga]
        XCTAssertEqual(try s.run(piece: piece, track: 0).map(\.title), ["Phrase 2"])
        let reference = try Query.multiple(piece: piece, queries: [s.rows[0].options(raga: piece.raga), s.rows[1].options(raga: piece.raga)])
        XCTAssertEqual(try s.run(piece: piece, track: 0), reference.answers)
        s.rows = [ga, bend]
        XCTAssertEqual(try s.run(piece: piece, track: 0), [])
        s.every = false
        XCTAssertEqual(try s.run(piece: piece, track: 0).map(\.title), ["Phrase 1", "Phrase 2"])
    }

    func testPitchSequencesUseThePiecesOwnPitches() throws {
        let piece = try piece()
        var s = QuerySetSpec()
        s.segmentation = .connectedSequenceOfTrajectories
        s.rows = [row { $0.category = .pitchSequenceLoose; $0.pitchSequence = [QueryPitch(swara: 4), QueryPitch(swara: 0)] }]
        let answers = try s.run(piece: piece, track: 0)
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers[0].trajectories.map(\.id), [0, 7, 0])
        XCTAssertEqual(s.rows[0].options(raga: piece.raga).pitchSequence?.map(\.numberedPitch), [p(4).numberedPitch, p(0).numberedPitch])
        XCTAssertEqual(s.rows[0].summary(raga: piece.raga), "includes P S")
    }

    func testLabelsAndTheirDesignators() throws {
        let piece = try piece()
        var s = QuerySetSpec()
        s.rows = [row { $0.category = .tala; $0.label = "Tintal"; $0.designator = .startsWith }]
        // Section labels only take includes / excludes; startsWith runs as includes.
        XCTAssertEqual(try s.run(piece: piece, track: 0).map(\.title), ["Phrase 2"])
        s.rows[0].designator = .excludes
        XCTAssertEqual(try s.run(piece: piece, track: 0).map(\.title), ["Phrase 1"])
        s.rows = [row { $0.category = .phraseType; $0.label = "Jhala" }]
        XCTAssertEqual(try s.run(piece: piece, track: 0).map(\.title), ["Phrase 2"])
        s.rows = [row { $0.category = .sectionTopLevel; $0.label = "Alap" }]
        XCTAssertEqual(try s.run(piece: piece, track: 0).map(\.title), ["Phrase 1"])
        XCTAssertEqual(QueryRowSpec.labels(for: .tala), ["Ektal", "Rupak", "Tintal"])
        XCTAssertTrue(QueryRowSpec.labels(for: .phraseType).contains("Jhala"))
    }

    func testSegmentationLimitsCategories() throws {
        let piece = try piece()
        XCTAssertFalse(QueryRowSpec.categories(for: .sequenceOfTrajectories, vocal: false).contains(.tala))
        XCTAssertTrue(QueryRowSpec.categories(for: .phrase, vocal: false).contains(.instArtType))
        XCTAssertTrue(QueryRowSpec.categories(for: .phrase, vocal: true).contains(.vocalArtType))
        var s = QuerySetSpec()
        s.segmentation = .sequenceOfTrajectories
        s.sequenceLength = 2
        s.maxDur = 2
        s.rows = [row { $0.category = .tala; $0.label = "Tintal" }]
        // A label row under a trajectory segmentation becomes the first allowed category (pitch).
        XCTAssertEqual(s.normalized(vocal: false).rows[0].category, .pitch)
        s.rows = [row { $0.category = .trajectoryID; $0.trajectoryID = 0 }]
        let ref = try Query.multiple(piece: piece, queries: [s.rows[0].options(raga: piece.raga)],
                                     segmentation: .sequenceOfTrajectories, sequenceLength: 2, maxDur: 2)
        XCTAssertEqual(try s.run(piece: piece, track: 0), ref.answers)
        XCTAssertEqual(try s.run(piece: piece, track: 0).count, 2)
    }

    func testSavedQueriesRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SavedQueryStore(url: dir.appendingPathComponent("Queries.json"))
        XCTAssertEqual(store.load(), [])
        var s = QuerySetSpec()
        s.every = false
        s.rows = [row { $0.category = .pitchSequenceStrict; $0.pitchSequence = [QueryPitch(swara: 1, raised: false, oct: 1)] },
                  row { $0.category = .compType; $0.label = "Bandish" }]
        try store.save(name: " Komal re ", spec: s)
        XCTAssertEqual(store.load().map(\.name), ["Komal re"])
        XCTAssertEqual(store.load()[0].spec, s)
        s.minDur = 1
        try store.save(name: "Komal re", spec: s)
        XCTAssertEqual(store.load().count, 1, "same name replaces")
        XCTAssertEqual(store.load()[0].spec.minDur, 1)
        try store.save(name: "Other", spec: QuerySetSpec())
        try store.delete(id: store.load()[0].id)
        XCTAssertEqual(store.load().map(\.name), ["Other"])
    }

    func testResultsCSV() throws {
        let piece = try piece()
        var s = QuerySetSpec()
        s.rows = [row { $0.category = .trajectoryID; $0.trajectoryID = 0 }]
        let csv = QueryResultsCSV.make(try s.run(piece: piece, track: 0), piece: piece)
        let lines = csv.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "match,title,start_s,end_s,duration_s,trajectories,pitches")
        XCTAssertTrue(lines[2].hasPrefix("2,Phrase 2,"))
        XCTAssertFalse(lines[1].contains("Silent"), "silences are left out")
    }
}
