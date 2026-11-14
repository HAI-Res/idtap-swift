import XCTest
@testable import IDTAPCore

/// Re-typing gives the new shape the pitches it draws with, and "divide into a simple multiple"
/// keeps the curve while adding a dot at every division.
final class DivideAndRetypeTests: XCTestCase {
    private let loc = TrajectoryLocation(track: 0, phraseIdx: 0, stringIdx: 0, trajIdx: 0)

    private func curve(_ t: Trajectory, _ n: Int = 40) -> [Double] {
        (0...n).map { t.compute(Double($0) / Double(n), logScale: true) }
    }

    func testABendRetypedAsALadleGetsAMiddlePitchAndEveryDotMovesTheCurve() throws {
        var p = EditFixtures.sitarPiece()
        let bend = p.trajectory(at: loc)!
        XCTAssertEqual(bend.id, 1)
        XCTAssertEqual(bend.pitches.count, 2)
        for shape in [4, 5] {
            var q = p
            try q.retypeTrajectory(at: loc, to: shape)
            let t = q.trajectory(at: loc)!
            XCTAssertEqual(t.pitches.count, 3, "shape \(shape)")
            XCTAssertEqual(t.logFreqs[0], bend.logFreqs[0], accuracy: 1e-9)
            XCTAssertEqual(t.logFreqs[2], bend.logFreqs[1], accuracy: 1e-9)
            XCTAssertEqual(t.logFreqs[1], (bend.logFreqs[0] + bend.logFreqs[1]) / 2, accuracy: 1e-9)
            let flat = curve(t).allSatisfy { abs($0 - curve(t)[0]) < 1e-9 }
            XCTAssertFalse(flat, "shape \(shape) should not draw flat")
            // Every dot, dragged up, changes the curve (no sargam magnet).
            let times = q.dragDotTimes(at: loc)
            for dot in times.indices {
                var r = q
                let lf = r.trajectory(at: loc)!.compute(dot == 0 ? 0 : (dot == times.count - 1 ? 1 : (t.durArray![0])), logScale: true)
                try r.moveDragDot(at: loc, dot: dot, time: times[dot], logFreq: lf + 0.2)
                XCTAssertNotEqual(curve(r.trajectory(at: loc)!), curve(t), "shape \(shape) dot \(dot) moved nothing")
            }
        }
        assertSettled(p)
        p.settleAfterEdit()
    }

    /// A fixed note keeps one pitch for both dots; re-typed as a shape that moves between
    /// pitches, every dot gets a pitch of its own, so each can be dragged up or down, with the
    /// sargam magnet on too.
    func testAFixedNoteRetypedAsAMovingShapeCanMoveEveryDot() throws {
        var p = EditFixtures.sitarPiece()
        try p.retypeTrajectory(at: loc, to: 0)
        // As loaded from a file: one pitch.
        let one = p.trajectory(at: loc)!.pitches[0]
        p.phraseGrid[0][0].trajectoryGrid[0][0].pitches = [one]
        let fixed = p.trajectory(at: loc)!
        XCTAssertEqual(fixed.pitches.count, 1)
        let magnet = p.raga.getFrequencies(low: 20, high: 20000).map { log2($0) }
        for shape in 1...6 {
            var q = p
            try q.retypeTrajectory(at: loc, to: shape)
            let t = q.trajectory(at: loc)!
            XCTAssertGreaterThanOrEqual(t.pitches.count, 2, "shape \(shape)")
            let times = q.dragDotTimes(at: loc)
            for dot in times.indices {
                var r = q
                var opts = DragDotOptions()
                opts.sargamMagnetLogFreqs = magnet
                let lf = fixed.logFreqs[0] + 0.3
                try r.moveDragDot(at: loc, dot: dot, time: times[dot], logFreq: lf, options: opts)
                XCTAssertNotEqual(curve(r.trajectory(at: loc)!), curve(t), "shape \(shape) dot \(dot) moved nothing")
            }
        }
    }

    /// A bend saved with one pitch (re-typed from a fixed note by an older build) still moves
    /// at every dot.
    func testABendWithOnePitchStillMovesAtEveryDot() throws {
        var p = EditFixtures.sitarPiece()
        let one = p.trajectory(at: loc)!.pitches[0]
        p.phraseGrid[0][0].trajectoryGrid[0][0].pitches = [one]
        let t = p.trajectory(at: loc)!
        let times = p.dragDotTimes(at: loc)
        for dot in times.indices {
            var r = p
            try r.moveDragDot(at: loc, dot: dot, time: times[dot], logFreq: one.logFreq + 0.3)
            XCTAssertNotEqual(curve(r.trajectory(at: loc)!), curve(t), "dot \(dot) moved nothing")
        }
    }

    /// Krintins and slides are made of their articulations: dividing one is refused.
    func testKrintinsAndSlidesAreNotDivided() throws {
        var p = EditFixtures.sitarPiece()
        try p.retypeTrajectory(at: loc, to: 7)
        let before = p.trajectory(at: loc)!
        XCTAssertThrowsError(try p.divideIntoSimpleMultiple(at: loc, parts: 3))
        XCTAssertEqual(p.trajectory(at: loc)!.id, before.id)
    }

    func testDivideIntoASimpleMultipleKeepsTheCurveAndAddsDots() throws {
        var p = EditFixtures.sitarPiece()
        let before = p.trajectory(at: loc)!
        for parts in [2, 3, 4, 8] {
            var q = p
            try q.divideIntoSimpleMultiple(at: loc, parts: parts)
            let t = q.trajectory(at: loc)!
            XCTAssertEqual(t.id, 6)
            XCTAssertEqual(t.pitches.count, parts + 1)
            XCTAssertEqual(t.durArray?.count, parts)
            XCTAssertEqual(t.durTot, before.durTot, accuracy: 1e-9)
            XCTAssertEqual(t.uniqueId, before.uniqueId)
            XCTAssertEqual(q.dragDotTimes(at: loc).count, parts + 1, "a dot at every division")
            // Same pitch at every division as the original curve.
            for i in 0...parts {
                let x = Double(i) / Double(parts)
                XCTAssertEqual(t.compute(x, logScale: true), before.compute(x, logScale: true), accuracy: 1e-6, "parts \(parts) at \(x)")
            }
            assertSettled(q)
        }
        XCTAssertThrowsError(try p.divideIntoSimpleMultiple(at: loc, parts: 1))
    }
}
