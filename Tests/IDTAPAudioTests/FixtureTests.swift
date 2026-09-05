// The fixtures load, describe what they claim to describe, and render.
//
// These run whether or not the web side has ever been generated: they are about the fixture set
// itself being coherent, which is worth pinning on its own — a fixture that silently stopped
// producing sound would make the conformance comparison pass for the wrong reason.

import XCTest
import IDTAPScore
@testable import IDTAPAudio

final class FixtureTests: XCTestCase {

    func testEveryFixtureLoadsAndSounds() throws {
        let docs = try SynthFixtures.documents()
        XCTAssertGreaterThanOrEqual(docs.count, 8, "the fixture set has shrunk")

        for doc in docs {
            XCTAssertFalse(doc.summary.isEmpty, "\(doc.name) has no summary")
            XCTAssertGreaterThan(doc.renderSeconds, 0, "\(doc.name) renders nothing")

            let e = try AudioEngine(sampleRate: 48_000)
            e.load(score: doc.makeScore())
            if !doc.meterPulses.isEmpty { e.setMetronome(enabled: true) }
            let out = e.renderOffline(duration: doc.renderSeconds)

            XCTAssertTrue(allFinite(out), "\(doc.name) produced a NaN or an infinity")
            XCTAssertGreaterThan(rms(out[...]), 1e-4, "\(doc.name) is silent")
            XCTAssertLessThan(peakLevel(out), 1.0, "\(doc.name) clipped")
        }
    }

    func testFixtureNamesMatchTheirFileNames() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: SynthFixtures.directory.path)
            .filter { $0.hasSuffix(".json") }
        for file in names {
            let doc = try ScoreDocument.load(
                contentsOf: SynthFixtures.directory.appendingPathComponent(file))
            XCTAssertEqual("\(doc.name).json", file,
                           "\(file) declares the name '\(doc.name)'")
        }
    }

    /// A sweep is the compact way a fixture writes a pitch contour, and both implementations
    /// have to expand it identically. This pins the Swift half.
    func testSweepExpansionIsGeometric() {
        let sweep = ScoreDocument.Sweep(fromHz: 220, toHz: 440, points: 5)
        let contour = sweep.contour
        XCTAssertEqual(contour.count, 5)
        XCTAssertEqual(pow(2, contour[0]), 220, accuracy: 1e-9)
        XCTAssertEqual(pow(2, contour[4]), 440, accuracy: 1e-9)
        XCTAssertEqual(pow(2, contour[2]), 311.126983722, accuracy: 1e-6)
    }

    func testRoundTripThroughJSON() throws {
        for doc in try SynthFixtures.documents() {
            let again = try ScoreDocument.decode(doc.encoded())
            XCTAssertEqual(doc, again, "\(doc.name) did not survive a JSON round trip")
        }
    }
}
