import XCTest
@testable import IDTAPCore

/// Real documents from Jon's `pull-fixtures.sh` pull (outside the repo). Skips when absent.
final class RealTranscriptionTests: XCTestCase {

    static let fixturesDir: URL = {
        if let o = ProcessInfo.processInfo.environment["IDTAP_FIXTURES"], !o.isEmpty {
            return URL(fileURLWithPath: (o as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/2026/MIT/projects/idtap/idtap-fixtures")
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
            // As opened, a real piece validates, apart from what the web itself leaves behind:
            // trajectories whose groupId names a group the phrase no longer has. (Save blocks
            // only problems an edit introduces, so these never make a piece unsavable.)
            let problems = piece.validate().filter { !$0.contains("names no group in the phrase") }
            XCTAssertEqual(problems, [], "\(name) does not validate as opened")
            XCTAssertEqual(score.tracks.count, piece.instrumentation.count, name)
            // The whole document survives a wire trip.
            // Except the reference's own drift on multi-track pieces (Core HANDOFF divergence 5):
            // each decode appends a sectionCatGrid row per extra track, and the second decode
            // marks those tracks' first phrases as section starts.
            let again = Piece.fromJSON(piece.toJSON(), ragaRules: rules)
            XCTAssertEqual(Self.withoutSectionDrift(again.toJSON(), tracks: piece.instrumentation.count).serialized(),
                           Self.withoutSectionDrift(piece.toJSON(), tracks: piece.instrumentation.count).serialized(),
                           "\(name) round trip")
        }
    }

    static func withoutSectionDrift(_ json: JSONValue, tracks: Int) -> JSONValue {
        guard tracks > 1, case .object(var obj) = json else { return json }
        obj["sectionCatGrid"] = obj["sectionCatGrid"].flatMap { $0.arrayValue }.map { .array(Array($0.prefix(1))) }
        obj["adHocSectionCatGrid"] = obj["adHocSectionCatGrid"].flatMap { $0.arrayValue }.map { .array(Array($0.prefix(1))) }
        if let grid = obj["phraseGrid"]?.arrayValue {
            obj["phraseGrid"] = .array(grid.enumerated().map { t, phrases in
                guard t > 0, let ps = phrases.arrayValue else { return phrases }
                return .array(ps.map { p in
                    guard case .object(var po) = p else { return p }
                    po["isSectionStart"] = nil
                    return .object(po)
                })
            })
        }
        return .object(obj)
    }
}
