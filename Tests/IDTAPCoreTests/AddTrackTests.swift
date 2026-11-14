import XCTest
@testable import IDTAPCore

/// Issue #17: one file holds several transcriptions of the same recording, as tracks.
final class AddTrackTests: XCTestCase {
    private func reload(_ p: Piece) throws -> Piece { Piece.fromJSON(try JSONValue.parse(p.toJSON().serializedData())) }

    /// A one-minute "model" transcription with a sung trajectory at 5–6 s.
    private func modelPiece(duration: Double) throws -> Piece {
        var m = Piece.newTranscription(title: "Model", ragaName: "Yaman", fundamental: 220, instrument: .vocalM, duration: duration)
        let lf = log2(220.0)
        _ = try m.insertTrajectory(track: 0, points: [TrajectoryPoint(time: 5, logFreq: lf), TrajectoryPoint(time: 6, logFreq: lf + 0.25)], id: 1)
        return m
    }

    func testAnEmptyTrackIsASilenceOverThePieceAndSurvivesItsFile() throws {
        var p = try modelPiece(duration: 60)
        let t = p.addTrack(instrument: .vocalM, title: "Raymond")
        XCTAssertEqual(t, 1)
        XCTAssertEqual(p.instrumentation, [.vocalM, .vocalM])
        XCTAssertEqual(p.trackTitles, ["", "Raymond"])
        XCTAssertEqual(p.phraseGrid[1].count, 1)
        XCTAssertEqual(p.phraseGrid[1][0].trajectories.map(\.id), [12])
        XCTAssertEqual(p.phraseGrid[1][0].durTot ?? 0, 60, accuracy: 1e-6)
        XCTAssertEqual(p.durTot ?? 0, 60, accuracy: 1e-6)
        XCTAssertEqual(p.validate(), [])
        let back = try reload(p)
        XCTAssertEqual(back.instrumentation, [.vocalM, .vocalM])
        XCTAssertEqual(back.trackTitles, ["", "Raymond"])
        XCTAssertEqual(back.validate(), [])
        // Track 0 is untouched.
        XCTAssertEqual(back.phraseGrid[0].flatMap(\.trajectories).map(\.id), p.phraseGrid[0].flatMap(\.trajectories).map(\.id))
    }

    func testDrawingIntoTheNewTrack() throws {
        var p = try modelPiece(duration: 30)
        let t = p.addTrack(instrument: .vocalM, title: "Hand")
        let lf = log2(220.0)
        let loc = try p.insertTrajectory(track: t, points: [TrajectoryPoint(time: 10, logFreq: lf), TrajectoryPoint(time: 11, logFreq: lf + 0.5)], id: 1)
        XCTAssertEqual(loc.track, 1)
        XCTAssertEqual(p.trajectory(at: loc)?.id, 1)
        XCTAssertEqual(p.phraseGrid[0].flatMap(\.trajectories).filter { $0.id != 12 }.count, 1, "track 0 unchanged")
        XCTAssertEqual(p.validate(), [])
        XCTAssertEqual(try reload(p).validate(), [])
    }

    func testAModelTrackShorterThanThePieceEndsInSilence() throws {
        var hand = Piece.newTranscription(title: "Hand", ragaName: "Yaman", fundamental: 220, instrument: .vocalM, duration: 90)
        let model = try modelPiece(duration: 60)
        let t = hand.addTrack(instrument: .vocalM, title: "Model", phrases: model.phraseGrid[0])
        XCTAssertEqual(hand.durTot ?? 0, 90, accuracy: 1e-6)
        let last = hand.phraseGrid[t].last!
        XCTAssertEqual((last.startTime ?? 0) + (last.durTot ?? 0), 90, accuracy: 1e-6)
        XCTAssertEqual(hand.phraseGrid[t].flatMap(\.trajectories).filter { $0.id == 1 }.count, 1)
        XCTAssertEqual(hand.validate(), [])
        XCTAssertEqual(try reload(hand).validate(), [])
    }

    func testAModelTrackLongerThanThePieceLengthensEveryTrack() throws {
        var hand = Piece.newTranscription(title: "Hand", ragaName: "Yaman", fundamental: 220, instrument: .vocalM, duration: 40)
        let model = try modelPiece(duration: 75)
        hand.addTrack(instrument: .vocalM, title: "Model", phrases: model.phraseGrid[0])
        XCTAssertEqual(hand.durTot ?? 0, 75, accuracy: 1e-6)
        for t in hand.phraseGrid.indices {
            let last = hand.phraseGrid[t].last!
            XCTAssertEqual((last.startTime ?? 0) + (last.durTot ?? 0), 75, accuracy: 1e-6, "track \(t)")
        }
        XCTAssertEqual(hand.validate(), [])
    }

    func testAThirdTrackOnAWebSavedTwoTrackPiece() throws {
        // piece.ts gives a reloaded two-track piece a third section row; the new track takes it.
        var p = try modelPiece(duration: 30)
        p.addTrack(instrument: .vocalM, title: "B")
        var back = try reload(p)
        XCTAssertEqual(back.instrumentation.count, 2)
        back.addTrack(instrument: .sitar, title: "C")
        XCTAssertEqual(back.instrumentation, [.vocalM, .vocalM, .sitar])
        XCTAssertEqual(back.trackTitles, ["", "B", "C"])
        XCTAssertEqual(back.sectionCatGrid[2].count, 1)
        XCTAssertEqual(back.validate(), [])
        XCTAssertEqual(try reload(back).validate(), [])
    }

    func testRenamingATrackSurvivesItsFile() throws {
        var p = try modelPiece(duration: 30)
        p.addTrack(instrument: .vocalM, title: "Model")
        p.renameTrack(0, title: " Raymond ")
        p.renameTrack(1, title: "Model (rerank)")
        p.renameTrack(5, title: "nothing")
        XCTAssertEqual(p.trackTitles, ["Raymond", "Model (rerank)"])
        XCTAssertEqual(try reload(p).trackTitles, ["Raymond", "Model (rerank)"])
        XCTAssertEqual(try reload(p).validate(), [])
    }
}
