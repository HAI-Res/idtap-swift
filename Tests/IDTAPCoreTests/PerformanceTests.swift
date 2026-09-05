import XCTest
@testable import IDTAPCore

/// A 30-minute-class sitar piece: ~400 phrases, ~3000 trajectories on two strings, chikaris,
/// four Tintal meters. Pins the load path's cost so a regression shows up here and not in the app.
final class PerformanceTests: XCTestCase {

    static let phraseCount = 400
    static let trajsPerPhrase = 7   // main string; the second string adds ~1 per phrase

    static func syntheticPiece() -> Piece {
        let raga = Raga(fundamental: 240)
        let r = raga.stratifiedRatios
        func pitch(_ swara: Int, _ oct: Int = 0) -> Pitch {
            Pitch(swara: swara, oct: oct, fundamental: 240, ratios: r)
        }
        var phrases: [Phrase] = []
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        for p in 0..<phraseCount {
            var main: [Trajectory] = []
            for k in 0..<trajsPerPhrase {
                let d = 0.3 + Double(next() % 100) / 100.0
                let a = pitch(next() % 7, next() % 2), b = pitch(next() % 7, next() % 2), c = pitch(next() % 7)
                switch (p + k) % 7 {
                case 0: main.append(Trajectory(id: 0, pitches: [a], durTot: d))
                case 1: main.append(Trajectory(id: 1, pitches: [a, b], durTot: d))
                case 2: main.append(Trajectory(id: 2, pitches: [a, b], durTot: d))
                case 3: main.append(Trajectory(id: 6, pitches: [a, b, c], durTot: d))
                case 4: main.append(Trajectory(id: 7, pitches: [a, b], durTot: d))
                case 5: main.append(Trajectory(id: 13, pitches: [a], durTot: d))
                default: main.append(Trajectory(id: 12, pitches: [], durTot: d, fundID12: 240))
                }
            }
            let mainDur = main.reduce(0) { $0 + $1.durTot }
            let jor: [Trajectory] = p % 3 == 0
                ? [Trajectory(id: 12, pitches: [], durTot: mainDur / 2, fundID12: 240),
                   Trajectory(id: 0, pitches: [pitch(0, 1)], durTot: mainDur / 2)]
                : []
            var phrase = Phrase(chikaris: ["0.25": Chikari(fundamental: 240), "1.50": Chikari(fundamental: 240)],
                                raga: raga, trajectoryGrid: [main, jor])
            phrase.isSectionStart = p % 40 == 0
            phrases.append(phrase)
        }
        // 33 cycles of 12 s = 396 s, so four meters 400 s apart do not overlap (validate() checks).
        let meters = (0..<4).compactMap { Meter.fromTala("Tintal", startTime: Double($0) * 400, tempo: 80, repetitions: 33) }
        return Piece(phrases: phrases, raga: raga, title: "perf", instrumentation: [.sitar], meters: meters)
    }

    func testLoadPathTimings() throws {
        let t0 = Date()
        let piece = Self.syntheticPiece()
        let construct = Date().timeIntervalSince(t0)
        let trajCount = piece.phraseGrid[0].reduce(0) { $0 + $1.trajectoryGrid.reduce(0) { $0 + $1.count } }
        let json = piece.toJSON()
        let t1 = Date()
        let text = json.serialized()
        let encode = Date().timeIntervalSince(t1)
        let t2 = Date()
        let parsed = try JSONValue.parse(Data(text.utf8))
        let parse = Date().timeIntervalSince(t2)
        let t3 = Date()
        let loaded = Piece.fromJSON(parsed)
        let decode = Date().timeIntervalSince(t3)
        let t4 = Date()
        let score = ScoreBuilder.build(loaded)
        let build = Date().timeIntervalSince(t4)
        let t5 = Date()
        let display = DisplayDescription.build(loaded)
        let displayTime = Date().timeIntervalSince(t5)

        let points = score.tracks.flatMap { $0.strings.flatMap(\.segments) }.reduce(0) { $0 + $1.logFreq.count }
        print("""
            perf: \(piece.phraseGrid[0].count) phrases, \(trajCount) trajectories, durTot \(Int(piece.durTot ?? 0)) s, \
            JSON \(text.utf8.count / 1024) KB
              construct  \(ms(construct)) ms
              encode     \(ms(encode)) ms
              parse      \(ms(parse)) ms
              fromJSON   \(ms(decode)) ms
              Score      \(ms(build)) ms (\(score.tracks[0].strings[0].segments.count) segments, \(points) points, \
            \(score.meterPulses.count) pulses, \(score.tracks[0].chikari?.strums.count ?? 0) strums)
              Display    \(ms(displayTime)) ms (\(display.trajectories.count) polylines, \(display.markers.count) markers)
            """)
        XCTAssertGreaterThanOrEqual(trajCount, 3000)
        let again = loaded.toJSON().serialized()
        if again != text, let dir = ProcessInfo.processInfo.environment["IDTAP_DUMP_DIR"] {
            try? text.write(toFile: dir + "/perf-a.json", atomically: true, encoding: .utf8)
            try? again.write(toFile: dir + "/perf-b.json", atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(again, text, "round trip")
        // Hard bound, generous for a debug build; release is far under it.
        XCTAssertLessThan(decode, 1.0, "Piece.fromJSON took \(ms(decode)) ms")
        XCTAssertLessThan(build, 2.0, "ScoreBuilder.build took \(ms(build)) ms")
        XCTAssertLessThan(displayTime, 2.0, "DisplayDescription.build took \(ms(displayTime)) ms")
    }

    func testMeasureFromJSON() throws {
        let parsed = try JSONValue.parse(Data(Self.syntheticPiece().toJSON().serialized().utf8))
        measure { _ = Piece.fromJSON(parsed) }
    }

    private func ms(_ s: TimeInterval) -> Int { Int((s * 1000).rounded()) }
}
