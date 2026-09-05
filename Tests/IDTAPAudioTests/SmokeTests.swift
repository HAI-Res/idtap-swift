import XCTest
import IDTAPScore
@testable import IDTAPAudio
final class AudioSmokeTests: XCTestCase {
    func testEngineCreatesAndTracksTime() throws {
        let e = try AudioEngine(sampleRate: 48_000)
        let seg = ScoreSegment(start: 0, duration: 1, logFreq: [8, 8.5])
        let score = Score(duration: 1, tracks: [ScoreTrack(instrument: .sitar, instrumentationName: "Sitar", strings: [ScoreString(segments: [seg])])])
        e.load(score: score)
        let out = e.renderOffline(duration: 0.5)
        XCTAssertEqual(out.count, 24_000)
        XCTAssertEqual(e.musicalTime, 0.5, accuracy: 1e-6)
    }
    func testSegmentInterpolation() {
        let seg = ScoreSegment(start: 1, duration: 2, logFreq: [8, 9])
        XCTAssertEqual(seg.logFreq(at: 2)!, 8.5, accuracy: 1e-6)
        XCTAssertNil(seg.logFreq(at: 0.5))
    }
}
