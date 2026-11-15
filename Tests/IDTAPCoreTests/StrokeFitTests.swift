import XCTest
@testable import IDTAPCore

final class StrokeFitTests: XCTestCase {
    /// A stroke from `f` over 1 s with a deterministic hand wobble of about ±`wobble`.
    private func stroke(_ f: (Double) -> Double, wobble: Double = 0.012, n: Int = 40) -> [TrajectoryPoint] {
        (0..<n).map { i in
            let x = Double(i) / Double(n - 1)
            return TrajectoryPoint(time: 10 + x, logFreq: f(x) + wobble * sin(Double(i) * 2.3) * cos(Double(i) * 0.7))
        }
    }

    func testAShakyLevelLineIsOneFixedNote() throws {
        let r = try XCTUnwrap(StrokeFit.fit(stroke { _ in 8 }))
        XCTAssertEqual(r.id, 0)
        XCTAssertEqual(r.points.count, 2)
        XCTAssertEqual(r.points[0].logFreq, 8, accuracy: 0.01)
    }

    func testAShakyGlideIsOneBend() throws {
        let r = try XCTUnwrap(StrokeFit.fit(stroke { StrokeFit.cosine($0, 8, 8.25) }))
        XCTAssertTrue([1, 2, 3].contains(r.id), "got \(r.id)")
        XCTAssertEqual(r.points.count, 2)
        XCTAssertEqual(r.points[0].time, 10, accuracy: 1e-9)
        XCTAssertEqual(r.points[1].time, 11, accuracy: 1e-9)
        XCTAssertEqual(r.points[1].logFreq, 8.25, accuracy: 0.02)
    }

    func testAnUpAndDownStrokeIsOneShapeWithFewDots() throws {
        let r = try XCTUnwrap(StrokeFit.fit(stroke { 8 + 0.25 * sin(.pi * $0) }))
        XCTAssertLessThanOrEqual(r.points.count, 3)
        XCTAssertLessThanOrEqual(r.error, StrokeFit.defaultTolerance)
    }

    func testAWavyStrokeIsOneSimpleMultipleOfAtMostFiveDots() throws {
        let r = try XCTUnwrap(StrokeFit.fit(stroke { 8 + 0.2 * sin(3 * .pi * $0) }))
        XCTAssertEqual(r.id, 6)
        XCTAssertLessThanOrEqual(r.points.count, 5)
        XCTAssertEqual(r.points.map(\.time), r.points.map(\.time).sorted())
    }

    func testTooShortAStrokeFitsNothing() {
        XCTAssertNil(StrokeFit.fit([TrajectoryPoint(time: 1, logFreq: 8)]))
        XCTAssertNil(StrokeFit.fit([TrajectoryPoint(time: 1, logFreq: 8), TrajectoryPoint(time: 1, logFreq: 9)]))
    }
}
