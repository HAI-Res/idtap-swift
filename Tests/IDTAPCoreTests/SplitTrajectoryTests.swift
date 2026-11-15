import XCTest
@testable import IDTAPCore

/// Double-click in Select: a trajectory cut in two at a point, with a new dot where the halves
/// meet and the line looking the same.
final class SplitTrajectoryTests: XCTestCase {
    private let loc = TrajectoryLocation(track: 0, phraseIdx: 0, stringIdx: 0, trajIdx: 0)

    private func lf(_ p: Piece, _ t: Double) -> Double? {
        for (i, traj) in p.phraseGrid[0][0].trajectoryGrid[0].enumerated() {
            let l = TrajectoryLocation(track: 0, phraseIdx: 0, stringIdx: 0, trajIdx: i)
            let s = p.absoluteStart(of: l)
            if t >= s - 1e-9, t <= s + traj.durTot + 1e-9 { return traj.compute((t - s) / traj.durTot, logScale: true) }
        }
        return nil
    }

    func testABendCutInTwoKeepsItsLineWithADotAtTheCut() throws {
        var p = EditFixtures.sitarPiece()
        let bend = p.trajectory(at: loc)!
        let start = p.absoluteStart(of: loc)
        let count = p.phraseGrid[0][0].trajectoryGrid[0].count
        let cutAt = start + bend.durTot * 0.4
        let before = (0...20).map { lf(p, start + bend.durTot * Double($0) / 20)! }

        let ids = try p.splitTrajectory(at: loc, time: cutAt)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(ids[0], bend.uniqueId, "the first half keeps the identity")
        XCTAssertEqual(p.phraseGrid[0][0].trajectoryGrid[0].count, count + 1)
        let a = p.trajectory(at: loc)!, b = p.trajectory(at: TrajectoryLocation(track: 0, phraseIdx: 0, stringIdx: 0, trajIdx: 1))!
        XCTAssertEqual(a.durTot + b.durTot, bend.durTot, accuracy: 1e-9)
        XCTAssertEqual(a.durTot, bend.durTot * 0.4, accuracy: 1e-9)
        // They meet at the cut, on the old curve, and keep the old ends.
        XCTAssertEqual(a.logFreqs.last!, b.logFreqs.first!, accuracy: 1e-9)
        XCTAssertEqual(a.logFreqs.first!, bend.logFreqs.first!, accuracy: 1e-9)
        XCTAssertEqual(b.logFreqs.last!, bend.logFreqs.last!, accuracy: 1e-9)
        let after = (0...20).map { lf(p, start + bend.durTot * Double($0) / 20)! }
        for (x, y) in zip(before, after) { XCTAssertEqual(x, y, accuracy: 0.02) }
        XCTAssertEqual(p.dragDotTimes(at: loc).last!, cutAt, accuracy: 1e-9, "a dot at the cut")
    }

    func testAFixedNoteCutsIntoTwoFixedNotes() throws {
        var p = EditFixtures.sitarPiece()
        try p.retypeTrajectory(at: loc, to: 0)
        let fixed = p.trajectory(at: loc)!
        try p.splitTrajectory(at: loc, time: p.absoluteStart(of: loc) + fixed.durTot / 2)
        let a = p.trajectory(at: loc)!, b = p.trajectory(at: TrajectoryLocation(track: 0, phraseIdx: 0, stringIdx: 0, trajIdx: 1))!
        XCTAssertEqual([a.id, b.id], [0, 0])
        XCTAssertEqual(a.logFreqs[0], fixed.logFreqs[0], accuracy: 1e-9)
        XCTAssertEqual(b.logFreqs[0], fixed.logFreqs[0], accuracy: 1e-9)
    }

    func testACutAtAnEndIsRefused() {
        var p = EditFixtures.sitarPiece()
        let start = p.absoluteStart(of: loc)
        XCTAssertThrowsError(try p.splitTrajectory(at: loc, time: start))
        XCTAssertThrowsError(try p.splitTrajectory(at: loc, time: start + p.trajectory(at: loc)!.durTot))
    }
}
