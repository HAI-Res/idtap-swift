import XCTest
@testable import IDTAPCore

/// A new transcription is valid, survives its file, takes drawing, and grows to fit a recording.
final class NewTranscriptionTests: XCTestCase {
    func testNewTranscriptionIsOneSilentPhraseThatSurvivesItsJSON() throws {
        for inst in [Instrument.vocalM, .sitar, .sarangi, .bansuri] {
            let p = Piece.newTranscription(title: "Test", ragaName: "Bhairavi", fundamental: 220, instrument: inst, duration: 90)
            XCTAssertEqual(p.phraseGrid.count, 1)
            XCTAssertEqual(p.phraseGrid[0].count, 1)
            XCTAssertEqual(p.durTot ?? 0, 90, accuracy: 1e-9)
            XCTAssertEqual(p.phraseGrid[0][0].trajectories.map(\.id), [12])
            XCTAssertEqual(p.validate(), [], "\(inst)")
            let back = Piece.fromJSON(try JSONValue.parse(p.toJSON().serializedData()))
            XCTAssertEqual(back.title, "Test")
            XCTAssertEqual(back.raga.name, "Bhairavi")
            XCTAssertEqual(back.raga.fundamental, 220, accuracy: 1e-9)
            XCTAssertEqual(back.instrumentation, [inst])
            XCTAssertEqual(back.durTot ?? 0, 90, accuracy: 1e-9)
            XCTAssertEqual(back.validate(), [], "\(inst) after its file")
        }
    }

    func testDrawingIntoANewTranscription() throws {
        var p = Piece.newTranscription(title: "Draw", ragaName: "Yaman", fundamental: 220, instrument: .vocalM, duration: 30)
        let lf = log2(220.0)
        let loc = try p.insertTrajectory(track: 0, points: [TrajectoryPoint(time: 5, logFreq: lf), TrajectoryPoint(time: 6, logFreq: lf + 0.25)], id: 1)
        XCTAssertEqual(p.trajectory(at: loc)?.id, 1)
        XCTAssertEqual(p.durTot ?? 0, 30, accuracy: 1e-6)
        XCTAssertEqual(p.validate(), [])
    }

    func testExtendToFitARecording() {
        var p = Piece.newTranscription(title: "Grow", ragaName: "Yaman", fundamental: 220, instrument: .sitar, duration: 60)
        p.extend(toDuration: 245.5)
        XCTAssertEqual(p.durTot ?? 0, 245.5, accuracy: 1e-6)
        let ph = p.phraseGrid[0][0]
        XCTAssertEqual((ph.startTime ?? 0) + (ph.durTot ?? 0), 245.5, accuracy: 1e-6)
        XCTAssertEqual(p.validate(), [])
        p.extend(toDuration: 100)   // never shortens
        XCTAssertEqual(p.durTot ?? 0, 245.5, accuracy: 1e-6)
    }
}
