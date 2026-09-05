import XCTest
@testable import IDTAPCore

/// Shared fixtures and checks for the editing operations.
enum EditFixtures {
    static let raga = Raga(fundamental: 240)
    static func pitch(_ swara: Int, _ oct: Int = 0) -> Pitch {
        Pitch(swara: swara, oct: oct, fundamental: 240, ratios: raga.stratifiedRatios)
    }

    /// Sitar, two phrases.
    ///   phrase 0 (3 s): bend S→P 1 s | silent 0.5 s | fixed P 1.5 s        second string: silent 3 s
    ///   phrase 1 (2 s): krintin P,G 1 s | fixed S 1 s (chikari at 0.5)     second string: fixed S 2 s
    static func sitarPiece() -> Piece {
        let t0 = Trajectory(id: 1, pitches: [pitch(0), pitch(4)], durTot: 1)
        let t1 = Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 240)
        let t2 = Trajectory(id: 0, pitches: [pitch(4)], durTot: 1.5)
        let p0 = Phrase(trajectories: [t0, t1, t2], raga: raga)
        let t3 = Trajectory(id: 7, pitches: [pitch(4), pitch(2)], durTot: 1)
        let t4 = Trajectory(id: 0, pitches: [pitch(0)], durTot: 1)
        let jor = Trajectory(id: 0, pitches: [pitch(0, 1)], durTot: 2)
        let p1 = Phrase(chikaris: ["0.50": Chikari(fundamental: 240)], raga: raga,
                        trajectoryGrid: [[t3, t4], [jor]])
        return Piece(phrases: [p0, p1], raga: raga, instrumentation: [.sitar])
    }

    /// Vocal (M), one phrase: "kā" S 1 s | "ā" R→G bend 1 s ending in "t" | silent 0.5 s | "i" S 1 s.
    static func vocalPiece() -> Piece {
        let t0 = Trajectory(id: 0, pitches: [pitch(0)], durTot: 1, instrumentation: .vocalM,
                            vowel: "ā", startConsonant: "ka")
        let t1 = Trajectory(id: 1, pitches: [pitch(1), pitch(2)], durTot: 1, instrumentation: .vocalM,
                            vowel: "ā", endConsonant: "ta")
        let t2 = Trajectory(id: 12, pitches: [], durTot: 0.5, fundID12: 240, instrumentation: .vocalM)
        let t3 = Trajectory(id: 0, pitches: [pitch(0)], durTot: 1, instrumentation: .vocalM, vowel: "i")
        let p = Phrase(trajectories: [t0, t1, t2, t3], raga: raga, instrumentation: ["Vocal (M)"])
        return Piece(phrases: [p], raga: raga, instrumentation: [.vocalM])
    }
}

extension XCTestCase {
    /// Every operation must leave a piece that survives the wire unchanged and whose timing is
    /// internally consistent.
    func assertSettled(_ piece: Piece, file: StaticString = #filePath, line: UInt = #line) {
        let json = piece.toJSON()
        let again = Piece.fromJSON(json)
        let a = json.serialized(), b = again.toJSON().serialized()
        if a != b, let dir = ProcessInfo.processInfo.environment["IDTAP_DUMP_DIR"] {
            try? a.write(toFile: dir + "/settled-a.json", atomically: true, encoding: .utf8)
            try? b.write(toFile: dir + "/settled-b.json", atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(b, a, "round trip", file: file, line: line)
        XCTAssertEqual(again, piece, "reload equals the edited value", file: file, line: line)
        for t in piece.phraseGrid.indices {
            var cursor = 0.0
            for (p, phrase) in piece.phraseGrid[t].enumerated() {
                XCTAssertEqual(phrase.startTime ?? -1, cursor, accuracy: 1e-9, "phrase \(p) start", file: file, line: line)
                XCTAssertEqual(phrase.pieceIdx, p, file: file, line: line)
                let main = phrase.trajectoryGrid[0].reduce(0) { $0 + $1.durTot }
                XCTAssertEqual(phrase.durTot ?? -1, main, accuracy: 1e-9, "phrase \(p) durTot", file: file, line: line)
                for s in phrase.trajectoryGrid.indices {
                    var inner = 0.0
                    for (i, traj) in phrase.trajectoryGrid[s].enumerated() {
                        XCTAssertEqual(traj.startTime ?? -1, inner, accuracy: 1e-9, "traj \(p)/\(s)/\(i) start", file: file, line: line)
                        XCTAssertEqual(traj.num, i, file: file, line: line)
                        XCTAssertEqual(traj.phraseIdx, p, file: file, line: line)
                        XCTAssertGreaterThan(traj.durTot, 0, file: file, line: line)
                        if let da = traj.durArray {
                            XCTAssertEqual(da.reduce(0, +), 1, accuracy: 1e-9, "traj \(p)/\(s)/\(i) durArray", file: file, line: line)
                        }
                        inner += traj.durTot
                    }
                    if piece.instrumentation[t].isPolyphonic || s == 0 {
                        XCTAssertEqual(inner, phrase.durTot ?? -1, accuracy: 1e-6, "string \(s) of phrase \(p) spans it", file: file, line: line)
                    }
                }
                cursor += phrase.durTot ?? 0
            }
            XCTAssertEqual(cursor, piece.durTot ?? -1, accuracy: 1e-9, file: file, line: line)
        }
    }
}

final class EditSupportTests: XCTestCase {
    func testFixturesAreSettled() {
        assertSettled(EditFixtures.sitarPiece())
        assertSettled(EditFixtures.vocalPiece())
    }

    func testNeighboursCrossPhrases() {
        let p = EditFixtures.sitarPiece()
        let lastOfPhrase0 = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2)
        XCTAssertEqual(p.nextLocation(onSameString: lastOfPhrase0), TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0))
        XCTAssertEqual(p.previousLocation(onSameString: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0)), lastOfPhrase0)
        XCTAssertNil(p.previousLocation(onSameString: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)))
        XCTAssertNil(p.nextLocation(onSameString: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 1)))
        // Second string neighbours stay on the second string.
        let jor = TrajectoryLocation(track: 0, phraseIdx: 1, stringIdx: 1, trajIdx: 0)
        XCTAssertEqual(p.previousLocation(onSameString: jor), TrajectoryLocation(track: 0, phraseIdx: 0, stringIdx: 1, trajIdx: 0))
        XCTAssertEqual(p.absoluteStart(of: TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 1)), 4, accuracy: 1e-9)
        let id = p.phraseGrid[0][1].trajectories[1].uniqueId
        XCTAssertEqual(p.location(ofTrajectory: id), TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 1))
    }

    func testSettleIsIdempotent() {
        var p = EditFixtures.sitarPiece()
        let before = p
        p.settleAfterEdit()
        XCTAssertEqual(p, before)
    }
}

final class InsertTrajectoryTests: XCTestCase {
    private let bend = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0)
    private let fixedP = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 2)
    private let silent = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 1)

    func testInsertSilentLeft() throws {
        var p = EditFixtures.sitarPiece()
        try p.insertSilentTrajectoryLeft(at: bend)
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [12, 1, 12, 0])
        XCTAssertEqual(trajs[0].durTot, 0.1, accuracy: 1e-9)
        XCTAssertEqual(trajs[1].durTot, 0.9, accuracy: 1e-9)
        XCTAssertEqual(p.durTot ?? -1, 5, accuracy: 1e-9, "the piece does not grow")
        assertSettled(p)
    }

    func testInsertSilentRefusals() {
        var p = EditFixtures.sitarPiece()
        XCTAssertThrowsError(try p.insertSilentTrajectoryLeft(at: silent)) { XCTAssertEqual($0 as? EditError, .silentTrajectory) }
        // The fixed P already follows a silence; the bend is already followed by one.
        XCTAssertThrowsError(try p.insertSilentTrajectoryLeft(at: fixedP)) { XCTAssertEqual($0 as? EditError, .neighbourAlreadySilent) }
        XCTAssertThrowsError(try p.insertSilentTrajectoryRight(at: bend)) { XCTAssertEqual($0 as? EditError, .neighbourAlreadySilent) }
        XCTAssertThrowsError(try p.insertSilentTrajectoryRight(at: TrajectoryLocation(track: 0, phraseIdx: 3, trajIdx: 0))) {
            XCTAssertEqual($0 as? EditError, .noSuchTrajectory(TrajectoryLocation(track: 0, phraseIdx: 3, trajIdx: 0)))
        }
    }

    func testInsertSilentRightOnAShortTrajectoryTakesATenth() throws {
        var p = EditFixtures.sitarPiece()
        // Shorten the fixed P so the 0.1 default would be too much; its right neighbour is the
        // krintin of phrase 1, which is not silent, so the insert is allowed.
        p.phraseGrid[0][0].trajectories[2].durTot = 0.15
        p.settleAfterEdit()
        try p.insertSilentTrajectoryRight(at: fixedP)
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [1, 12, 0, 12])
        XCTAssertEqual(trajs[3].durTot, 0.015, accuracy: 1e-9)
        XCTAssertEqual(trajs[2].durTot, 0.135, accuracy: 1e-9)
        assertSettled(p)
    }

    func testInsertSilentRightShortensTheLastSegmentOfAMultiSegmentTrajectory() throws {
        var p = EditFixtures.sitarPiece()
        let krintin = TrajectoryLocation(track: 0, phraseIdx: 1, trajIdx: 0)
        let before = p.trajectory(at: krintin)!
        XCTAssertEqual(before.durArray!, [0.2, 0.8])
        try p.insertSilentTrajectoryRight(at: krintin)
        let after = p.phraseGrid[0][1].trajectories[0]
        XCTAssertEqual(after.durTot, 0.9, accuracy: 1e-9)
        XCTAssertEqual(after.durArray![0] * after.durTot, 0.2, accuracy: 1e-9, "first segment untouched")
        XCTAssertEqual(after.durArray![1] * after.durTot, 0.7, accuracy: 1e-9)
        XCTAssertEqual(p.phraseGrid[0][1].trajectories[1].id, 12)
        // The krintin's hammer-off follows its boundary to the new key.
        XCTAssertEqual(after.articulations.count, 2)
        XCTAssertEqual(after.articulations[jsNumberString(after.durArray![0])]?.name, "hammer-off")
        assertSettled(p)
    }

    func testInsertFixedLeftMovesThePluck() throws {
        var p = EditFixtures.sitarPiece()
        try p.insertFixedTrajectoryLeft(at: bend)
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [0, 1, 12, 0])
        XCTAssertEqual(trajs[0].durTot, 0.1, accuracy: 1e-9)
        XCTAssertEqual(trajs[0].pitches.map(\.swara), [0, 0])
        XCTAssertEqual(trajs[0].articulations["0.00"]?.name, "pluck")
        XCTAssertEqual(trajs[0].articulations["0.00"]?.strokeNickname, "da")
        XCTAssertNil(trajs[1].articulations["0.00"], "the bend gave up its pluck")
        XCTAssertEqual(trajs[1].durTot, 0.9, accuracy: 1e-9)
        assertSettled(p)
    }

    func testInsertFixedRefusesAFixedTrajectory() {
        var p = EditFixtures.sitarPiece()
        XCTAssertThrowsError(try p.insertFixedTrajectoryLeft(at: fixedP)) { XCTAssertEqual($0 as? EditError, .fixedTrajectory) }
        XCTAssertThrowsError(try p.insertFixedTrajectoryRight(at: fixedP)) { XCTAssertEqual($0 as? EditError, .fixedTrajectory) }
    }

    func testInsertFixedRightOnTheLastPitchWithoutArticulations() throws {
        var p = EditFixtures.sitarPiece()
        try p.insertFixedTrajectoryRight(at: bend)
        let trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [1, 0, 12, 0])
        XCTAssertEqual(trajs[1].pitches.map(\.swara), [4, 4])
        XCTAssertTrue(trajs[1].articulations.isEmpty)
        XCTAssertEqual(trajs[0].articulations["0.00"]?.name, "pluck", "the bend keeps its pluck")
        assertSettled(p)
    }

    func testInsertFixedMovesConsonantsOnAVocalTrack() throws {
        var p = EditFixtures.vocalPiece()
        let bendLoc = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 1)
        try p.insertFixedTrajectoryRight(at: bendLoc)
        var trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs.map(\.id), [0, 1, 0, 12, 0])
        XCTAssertEqual(trajs[2].endConsonant, "ta")
        XCTAssertEqual(trajs[2].articulations["1.00"]?.name, "consonant")
        XCTAssertNil(trajs[1].endConsonant)
        XCTAssertNil(trajs[1].articulations["1.00"])
        XCTAssertEqual(trajs[2].vowel, "ā")
        // Now the start consonant: turn the first fixed trajectory into a bend so it qualifies.
        p.phraseGrid[0][0].trajectories[0] = Trajectory(id: 1, pitches: [EditFixtures.pitch(0), EditFixtures.pitch(1)],
                                                        durTot: 1, instrumentation: .vocalM, vowel: "ā",
                                                        startConsonant: "ka")
        p.settleAfterEdit()
        try p.insertFixedTrajectoryLeft(at: TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 0))
        trajs = p.phraseGrid[0][0].trajectories
        XCTAssertEqual(trajs[0].startConsonant, "ka")
        XCTAssertEqual(trajs[0].articulations["0.00"]?.name, "consonant")
        XCTAssertNil(trajs[1].startConsonant)
        XCTAssertNil(trajs[1].articulations["0.00"])
        assertSettled(p)
    }
}
