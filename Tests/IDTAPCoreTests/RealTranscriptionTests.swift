import XCTest
@testable import IDTAPCore

/// Real documents from Jon's `pull-fixtures.sh` pull (outside the repo). Skips when absent.
final class RealTranscriptionTests: XCTestCase {

    static let fixturesDir: URL = {
        if let o = ProcessInfo.processInfo.environment["IDTAP_FIXTURES"], !o.isEmpty {
            return URL(fileURLWithPath: (o as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/2026/idtap_project/idtap-fixtures")
    }()

    func testDecodeGraftBuildEveryTranscription() throws {
        let dir = Self.fixturesDir.appendingPathComponent("transcriptions")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              !names.filter({ $0.hasSuffix(".json") }).isEmpty else {
            print("skipping real transcriptions: nothing at \(dir.path) (run scripts/pull-fixtures.sh)")
            return
        }
        for name in names.filter({ $0.hasSuffix(".json") }).sorted() {
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            let json = try JSONValue.parse(data)
            var rules: JSONValue? = nil
            if let ragaName = json["raga"]?.string("name") {
                let ragaURL = Self.fixturesDir.appendingPathComponent("ragas/\(ragaName).json")
                if let rd = try? Data(contentsOf: ragaURL) { rules = try? JSONValue.parse(rd) }
            }
            let t0 = Date()
            let piece = Piece.fromJSON(json, ragaRules: rules)
            let decodeMs = Date().timeIntervalSince(t0) * 1000
            let score = ScoreBuilder.build(piece)
            let display = DisplayDescription.build(piece)
            let segments = score.tracks.flatMap { $0.strings.flatMap(\.segments) }
            let points = segments.reduce(0) { $0 + $1.logFreq.count }
            print("\(name): \(piece.title) — \(piece.instrumentation.map(\.rawValue)) " +
                  "\(piece.phraseGrid.map(\.count)) phrases, durTot \(piece.durTot ?? 0), " +
                  "decode \(Int(decodeMs)) ms; score: \(score.tracks.count) tracks, " +
                  "\(segments.count) segments, \(points) points, \(score.meterPulses.count) pulses, " +
                  "\(score.tracks.compactMap(\.chikari).reduce(0) { $0 + $1.strums.count }) strums; " +
                  "display: \(display.trajectories.count) polylines, \(display.markers.count) markers")
            XCTAssertGreaterThan(piece.durTot ?? 0, 0, name)
            XCTAssertEqual(score.tracks.count, piece.instrumentation.count, name)
            // The whole document survives a wire trip.
            let again = Piece.fromJSON(piece.toJSON(), ragaRules: rules)
            XCTAssertEqual(again.toJSON().serialized(), piece.toJSON().serialized(), "\(name) round trip")
        }
    }
}
