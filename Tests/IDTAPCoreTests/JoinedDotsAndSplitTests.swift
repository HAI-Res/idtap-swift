import XCTest
@testable import IDTAPCore

/// A dot where two trajectories meet moves both (the line stays joined), and a Simple Multiple
/// splits into separate bends along the same curve.
final class JoinedDotsAndSplitTests: XCTestCase {
    private func loc(_ i: Int) -> TrajectoryLocation { TrajectoryLocation(track: 0, phraseIdx: 0, stringIdx: 0, trajIdx: i) }

    /// Vocal: S→G bend 1 s, joined to a fixed G 1 s, joined to a G→R bend 1 s.
    private func joinedPiece() -> Piece {
        let raga = Raga()
        func p(_ s: Int) -> Pitch { Pitch(swara: s, oct: 0, fundamental: raga.fundamental, ratios: raga.stratifiedRatios) }
        let a = Trajectory(id: 1, pitches: [p(0), p(2)], durTot: 1, instrumentation: .vocalM)
        let b = Trajectory(id: 0, pitches: [p(2)], durTot: 1, instrumentation: .vocalM)
        let c = Trajectory(id: 1, pitches: [p(2), p(1)], durTot: 1, instrumentation: .vocalM)
        let ph = Phrase(trajectories: [a, b, c], raga: raga, instrumentation: ["Vocal (M)"])
        var piece = Piece(phrases: [ph], raga: raga, instrumentation: [.vocalM])
        piece.settleAfterEdit()
        return piece
    }

    private var joined: DragDotOptions { var o = DragDotOptions(); o.moveJoinedNeighbours = true; return o }

    func testDraggingAJoinedEndMovesTheNeighbourToo() throws {
        var piece = joinedPiece()
        let g = piece.trajectory(at: loc(0))!.logFreqs[1]
        let r = piece.trajectory(at: loc(2))!.logFreqs[1]
        let t = piece.dragDotTimes(at: loc(0))[1]
        // A small move (well under the 0.05 neighbour-snap distance) still moves the joint.
        try piece.moveDragDot(at: loc(0), dot: 1, time: t, logFreq: g + 0.02, options: joined)
        XCTAssertEqual(piece.trajectory(at: loc(0))!.logFreqs[1], g + 0.02, accuracy: 1e-9)
        // The fixed note after it moves whole, and stays joined to the bend after it.
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs.first!, g + 0.02, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs.last!, g + 0.02, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(2))!.logFreqs[0], g + 0.02, accuracy: 1e-9, "the bend after the fixed note follows it")
        XCTAssertEqual(piece.trajectory(at: loc(2))!.logFreqs[1], r, accuracy: 1e-9, "its far end stays")
        assertSettled(piece)
    }

    func testDraggingAStartDotMovesThePreviousEnd() throws {
        var piece = joinedPiece()
        let g = piece.trajectory(at: loc(2))!.logFreqs[0]
        let t = piece.dragDotTimes(at: loc(2))[0]
        try piece.moveDragDot(at: loc(2), dot: 0, time: t + 0.1, logFreq: g - 0.1, options: joined)
        XCTAssertEqual(piece.trajectory(at: loc(2))!.logFreqs[0], g - 0.1, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs[0], g - 0.1, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.durTot, 1.1, accuracy: 1e-9)
        assertSettled(piece)
    }

    /// Bend → fixed note at the end of the line: dragging the fixed note's FAR (end) dot moves
    /// the whole note, so the bend's end follows (and likewise the start dot pulls the bend after).
    func testEitherDotOfAFixedNoteKeepsBothSidesJoined() throws {
        var piece = joinedPiece()
        let g = piece.trajectory(at: loc(1))!.logFreqs[0]
        let times = piece.dragDotTimes(at: loc(1))
        try piece.moveDragDot(at: loc(1), dot: 1, time: times[1], logFreq: g + 0.1, options: joined)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs[0], g + 0.1, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(0))!.logFreqs[1], g + 0.1, accuracy: 1e-9, "the bend before follows")
        XCTAssertEqual(piece.trajectory(at: loc(2))!.logFreqs[0], g + 0.1, accuracy: 1e-9, "the bend after follows")
        try piece.moveDragDot(at: loc(1), dot: 0, time: times[0], logFreq: g - 0.1, options: joined)
        XCTAssertEqual(piece.trajectory(at: loc(0))!.logFreqs[1], g - 0.1, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(2))!.logFreqs[0], g - 0.1, accuracy: 1e-9)
        assertSettled(piece)
    }

    /// The same at the very end of a line, with a vibrato as the last note.
    func testVibratoEndingTheLineKeepsTheBendJoined() throws {
        var piece = joinedPiece()
        piece.phraseGrid[0][0].trajectoryGrid[0].removeLast()
        piece.phraseGrid[0][0].trajectoryGrid[0][1].id = 13
        piece.phraseGrid[0][0].trajectoryGrid[0].append(Trajectory(id: 12, pitches: [], durTot: 1, fundID12: piece.raga.fundamental, instrumentation: .vocalM))
        piece.settleAfterEdit()
        let g = piece.trajectory(at: loc(1))!.logFreqs[0]
        let times = piece.dragDotTimes(at: loc(1))
        try piece.moveDragDot(at: loc(1), dot: times.count - 1, time: times.last! + 0.2, logFreq: g + 0.1, options: joined)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs[0], g + 0.1, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(0))!.logFreqs[1], g + 0.1, accuracy: 1e-9, "the bend before follows")
        assertSettled(piece)
    }

    func testWithoutTheOptionTheWebBehaviourIsKept() throws {
        var piece = joinedPiece()
        let g = piece.trajectory(at: loc(0))!.logFreqs[1]
        let t = piece.dragDotTimes(at: loc(0))[1]
        try piece.moveDragDot(at: loc(0), dot: 1, time: t, logFreq: g + 0.2)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs[0], g, accuracy: 1e-9)
    }

    func testUnjoinedNeighboursStayPut() throws {
        var piece = joinedPiece()
        // Drag the bend's start: nothing before it.
        let s = piece.trajectory(at: loc(0))!.logFreqs[0]
        XCTAssertTrue(piece.joinedNeighbours(at: loc(0), dot: 0).isEmpty)
        try piece.moveDragDot(at: loc(0), dot: 0, time: 0, logFreq: s + 0.1, options: joined)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs[0], piece.trajectory(at: loc(0))!.logFreqs[1], accuracy: 1e-9)
    }

    /// A re-attack (a pluck at the start of the bend after the fixed note) stops the carry-on.
    func testCarryingThroughAFixedNoteStopsAtAReattack() throws {
        var piece = joinedPiece()
        piece.phraseGrid[0][0].trajectoryGrid[0][2].articulations["0.00"] = Articulation(name: "pluck", stroke: "d", strokeNickname: "da")
        let g = piece.trajectory(at: loc(0))!.logFreqs[1]
        let t = piece.dragDotTimes(at: loc(0))[1]
        try piece.moveDragDot(at: loc(0), dot: 1, time: t, logFreq: g + 0.02, options: joined)
        XCTAssertEqual(piece.trajectory(at: loc(1))!.logFreqs[0], g + 0.02, accuracy: 1e-9)
        XCTAssertEqual(piece.trajectory(at: loc(2))!.logFreqs[0], g, accuracy: 1e-9, "the plucked bend keeps its pitch")
    }

    /// The Pluck checkbox: on adds a pluck at the start, off removes only a pluck.
    func testPluckOnAndOff() throws {
        var piece = joinedPiece()
        try piece.setPluck(at: loc(0), true)
        XCTAssertEqual(piece.trajectory(at: loc(0))!.articulations["0.00"]?.name, "pluck")
        try piece.setPluck(at: loc(0), false)
        XCTAssertNil(piece.trajectory(at: loc(0))!.articulations["0.00"])
        piece.phraseGrid[0][0].trajectoryGrid[0][0].articulations["0.00"] = Articulation(name: "slide")
        XCTAssertThrowsError(try piece.setPluck(at: loc(0), true), "a slide is not replaced by a pluck")
        try piece.setPluck(at: loc(0), false)
        XCTAssertEqual(piece.trajectory(at: loc(0))!.articulations["0.00"]?.name, "slide", "a slide is not a pluck")
    }

    func testSplitASimpleMultipleIntoSeparateBends() throws {
        var piece = joinedPiece()
        let before = piece.trajectory(at: loc(0))!
        try piece.divideIntoSimpleMultiple(at: loc(0), parts: 7)
        let chain = piece.trajectory(at: loc(0))!
        let ids = try piece.splitIntoSeparateBends(at: loc(0))
        XCTAssertEqual(ids.count, 7)
        let grid = piece.phraseGrid[0][0].trajectoryGrid[0]
        XCTAssertEqual(grid.count, 7 + 2)
        for i in 0..<7 {
            let t = grid[i]
            XCTAssertEqual(t.id, 1)
            XCTAssertEqual(t.uniqueId, ids[i])
            XCTAssertEqual(t.durTot, before.durTot / 7, accuracy: 1e-9)
            XCTAssertEqual(t.logFreqs[0], chain.logFreqs[i], accuracy: 1e-9)
            XCTAssertEqual(t.logFreqs[1], chain.logFreqs[i + 1], accuracy: 1e-9)
            if i > 0 { XCTAssertEqual(t.logFreqs[0], grid[i - 1].logFreqs[1], accuracy: 1e-12, "parts are joined") }
        }
        // The curve is unchanged: sample the same absolute times.
        for k in 0...70 {
            let x = Double(k) / 70
            let part = min(6, Int(x * 7))
            let local = x * 7 - Double(part)
            XCTAssertEqual(grid[part].compute(local, logScale: true), chain.compute(x, logScale: true), accuracy: 1e-6)
        }
        XCTAssertEqual(grid[7].logFreqs[0], chain.logFreqs[7], accuracy: 1e-9, "still joined to the next note")
        assertSettled(piece)
        // A bend that is not a chain cannot be split.
        XCTAssertThrowsError(try piece.splitIntoSeparateBends(at: loc(0)))
    }

    func testSplitKeepsArticulationsAndConsonantsAtTheEnds() throws {
        var piece = joinedPiece()
        try piece.divideIntoSimpleMultiple(at: loc(0), parts: 3)
        piece.phraseGrid[0][0].trajectoryGrid[0][0].startConsonant = "ka"
        piece.phraseGrid[0][0].trajectoryGrid[0][0].endConsonant = "ta"
        piece.phraseGrid[0][0].trajectoryGrid[0][0].vowel = "ā"
        piece.phraseGrid[0][0].trajectoryGrid[0][0].articulations = ["1.00": Articulation(name: "dampen")]
        try piece.splitIntoSeparateBends(at: loc(0))
        let g = piece.phraseGrid[0][0].trajectoryGrid[0]
        XCTAssertEqual(g[0].startConsonant, "ka"); XCTAssertNil(g[1].startConsonant); XCTAssertNil(g[2].startConsonant)
        XCTAssertEqual(g[2].endConsonant, "ta"); XCTAssertNil(g[0].endConsonant)
        XCTAssertEqual(g.prefix(3).map(\.vowel), ["ā", "ā", "ā"])
        // (A vocal line never plucks, so only the ending articulation is checked here.)
        XCTAssertEqual(g[2].articulations["1.00"]?.name, "dampen")
        XCTAssertNil(g[0].articulations["1.00"]); XCTAssertNil(g[1].articulations["1.00"])
    }
}
