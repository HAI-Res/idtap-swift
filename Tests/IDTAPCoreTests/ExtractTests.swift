import XCTest
@testable import IDTAPCore

final class ExtractTests: XCTestCase {
    private func p(_ s: Int, _ o: Int = 0) -> Pitch { EditFixtures.pitch(s, o) }

    /// Phrase 0: S R G | silence | G R S (silence-separated, both end ...R S? no: G R S). Phrase 1: S G P.
    private func piece() -> Piece {
        let raga = EditFixtures.raga
        let a = [0, 1, 2].map { Trajectory(id: 0, pitches: [p($0)], durTot: 1) }
        let b = [2, 1, 0].map { Trajectory(id: 0, pitches: [p($0)], durTot: 1) }
        let ph0 = Phrase(trajectories: a + [Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 240)] + b, raga: raga)
        let ph1 = Phrase(chikaris: ["1.00": Chikari(fundamental: 240)], raga: raga,
                         trajectoryGrid: [[0, 2, 4].map { Trajectory(id: 0, pitches: [p($0)], durTot: 1) }, []])
        var piece = Piece(phrases: [ph0, ph1], raga: raga, title: "x", id: "abc", instrumentation: [.sitar], soloist: "Someone")
        piece.settleAfterEdit()
        return piece
    }

    func testDisplayTime() {
        XCTAssertEqual(displayTime(0), "0:00")
        XCTAssertEqual(displayTime(65.4), "1:05")
        XCTAssertEqual(displayTime(3725), "1:02:05")
    }

    func testSegmentations() throws {
        let q = piece()
        var o = ExtractOptions()
        var ex = try Extractor(piece: q, options: o)
        XCTAssertEqual(try ex.segments.map { ($0.start, $0.end, $0.trajectories.count) }.map { "\($0.0)-\($0.1):\($0.2)" }, ["0.0-6.5:7", "6.5-9.5:3"])
        o.segmentation = .silence
        ex = try Extractor(piece: q, options: o)
        // The run after the last silence reaches the end of the piece (no closing silence).
        func span(_ s: ExtractSegment) -> String { "\((s.start * 1e6).rounded() / 1e6)-\((s.end * 1e6).rounded() / 1e6)" }
        XCTAssertEqual(try ex.segments.map(span), ["0.0-3.5", "3.5-9.5"])
        o.segmentation = .melodicDiscontinuity
        ex = try Extractor(piece: q, options: o)
        // Every fixed pitch differs from the next except phrase 0's last S running into phrase
        // 1's first S: eight segments for nine sounding trajectories.
        XCTAssertEqual(try ex.segments.count, 8)
        XCTAssertEqual(try ex.segments[5].trajectories.count, 2)
        o.segmentation = .chikari
        ex = try Extractor(piece: q, options: o)
        // Plucks at every sounding trajectory; the chikari at 7.5 closes the run before it.
        XCTAssertEqual(try ex.segments.map(span), ["0.0-7.5", "7.5-9.5"])
        var vocal = ExtractOptions(); vocal.segmentation = .chikari
        XCTAssertThrowsError(try Extractor(piece: EditFixtures.vocalPiece(), options: vocal).segments, "chikari segmentation is sitar-only")
        var deg = ExtractOptions(); deg.pitchRepresentation = .scaleDegree
        var both = q
        try both.setRagaRule(swara: 1, lowered: true, present: true)
        XCTAssertThrowsError(try Extractor(piece: both, options: deg), "two re variants: duplicate swara")
    }

    func testSegmentOutputsAndEndings() throws {
        let q = piece()
        var o = ExtractOptions(); o.pitchRepresentation = .sargamLetter
        let ex = try Extractor(piece: q, options: o)
        let outs = try ex.segmentOutputs
        XCTAssertEqual(outs.map { $0.pitches.map(\.description).joined() }, ["SRGGRS", "SGP"])
        XCTAssertEqual(try ex.allEnds.map { $0.map(\.description).joined() }, ["GRS", "SGP"])
        XCTAssertEqual(try ex.uniqueEnds.map { $0.map(\.description).joined() }, ["GRS", "SGP"])
        let subs = try ex.backPropagatedFromEndsPitchSubSegments
        XCTAssertEqual(subs[0].map { $0.map(\.description).joined() }, ["SRG", "GRS"], "runs cut where a pitch repeats")
        XCTAssertEqual(subs[1].map { $0.map(\.description).joined() }, ["SGP"])
        let even = try ex.evenlyInsertedBackPropagatedFromEndsPitchSubSegments
        XCTAssertEqual(even[1].map { $0.map(\.description) }, [["S", "G", "P"]])
        XCTAssertEqual(even[0].map { $0.map(\.description) }, [["S", "R", "G"], ["G", "R", "S"]])
        // Re-articulated repeats are kept, silent ones dropped.
        var r = EditFixtures.sitarPiece()
        r.phraseGrid[0][1].trajectories[1] = Trajectory(id: 0, pitches: [p(4)], durTot: 1)   // P after the krintin's G? no: krintin P,G then P plucked again
        r.settleAfterEdit()
        let ex2 = try Extractor(piece: r, options: o)
        XCTAssertEqual(try ex2.segmentOutputs[1].pitches.map(\.description).joined(), "PGP")
    }

    func testSheetsAndJSON() throws {
        let q = piece()
        var o = ExtractOptions(); o.pitchRepresentation = .sargamLetter
        let sheets = try q.excelRows(options: o)
        XCTAssertEqual(sheets.map(\.title), ["Segments separated", "Segments separated end aligned", "Segments combined", "Ending Sequences", "Aligned Segmented Ending Sequences with Inserts"])
        let sep = sheets[0]
        XCTAssertEqual(sep.rows.count, 6 + 1 + 2)
        XCTAssertEqual(sep.rows[0], [.string("Soloist"), .string("Someone")])
        XCTAssertEqual(sep.rows[3], [.link(text: "Swara.Studio Editor", url: "https://swara.studio/editor?id=abc")])
        XCTAssertEqual(sep.rows[4], [.string("Segmentation Method"), .string("user-defined")])
        XCTAssertEqual(sep.rows[6], Extractor.header)
        XCTAssertEqual(sep.rows[7], [.empty, .empty, .number(1), .string("0:00"), .string("0:07"), .string("S"), .string("R"), .string("G"), .string("G"), .string("R"), .string("S")])
        XCTAssertEqual(sep.rows[8].count, 5 + 3)
        // End aligned: phrase 1's three pitches sit under the last three columns.
        XCTAssertEqual(sheets[1].rows[8], [.empty, .empty, .number(2), .string("0:07"), .string("0:10"), .empty, .empty, .empty, .string("S"), .string("G"), .string("P")])
        XCTAssertEqual(sheets[2].rows[7][5], .string("S, R, G, G, R, S"))
        // Ending sequences: both endings occur once; first-seen order.
        XCTAssertEqual(sheets[3].rows[7][2], .number(1))
        XCTAssertEqual(sheets[3].rows[8][2], .number(2))
        XCTAssertEqual(sheets[3].rows[8].suffix(3).map(\.description), ["S", "G", "P"])
        // Segmented with inserts: phrase 0 = [S R G][G R S] flattened; phrase 1 padded to align.
        XCTAssertEqual(sheets[4].rows[7].suffix(6).map(\.description), ["S", "R", "G", "G", "R", "S"])
        XCTAssertEqual(sheets[4].rows[8].suffix(6).map(\.description), ["", "", "", "S", "G", "P"])
        let json = try q.jsonExport(options: o)
        XCTAssertEqual(json["segments"]?.arrayValue?.count, 2)
        XCTAssertEqual(json["sheets"]?.arrayValue?.count, 5)
        XCTAssertEqual(json["segments"]?.arrayValue?[1]["pitches"]?.arrayValue?.map(\.stringValue), ["S", "G", "P"])
        XCTAssertEqual(json["pitchRepresentation"]?.stringValue, "sargamLetter")
        // Pitch numbers come out as numbers.
        let numeric = try q.jsonExport()
        XCTAssertEqual(numeric["segments"]?.arrayValue?[1]["pitches"]?.arrayValue?.compactMap(\.doubleValue), [0, 4, 7])
    }
}
