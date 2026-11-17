import XCTest
import IDTAPScore
@testable import IDTAPAudio

/// The mixer's channel strips: pan per track, and each track's meter.
final class MixerChannelTests: XCTestCase {
    private func engine() throws -> AudioEngine {
        let e = try AudioEngine(sampleRate: 48_000)
        let seg = ScoreSegment(start: 0, duration: 2, logFreq: [8, 8])
        e.load(score: Score(duration: 2, tracks: [ScoreTrack(instrument: .vocalMale, instrumentationName: "Vocal (M)", strings: [ScoreString(segments: [seg])])]))
        return e
    }

    private func render(_ e: AudioEngine, seconds: Double) -> (l: Float, r: Float) {
        var l = [Float](repeating: 0, count: 512), r = l
        var pl: Float = 0, pr: Float = 0
        e.seek(to: 0.2); e.play()
        for _ in 0..<Int(seconds * 48_000 / 512) {
            e.render(left: &l, right: &r, frames: 512)
            pl = max(pl, l.map(abs).max()!); pr = max(pr, r.map(abs).max()!)
        }
        e.pause()
        return (pl, pr)
    }

    func testCentredTrackIsEvenAndMetered() throws {
        let e = try engine()
        _ = e.takePeaks(trackCount: 1)
        let p = render(e, seconds: 0.5)
        XCTAssertGreaterThan(p.l, 0.001)
        XCTAssertEqual(p.l, p.r, accuracy: 1e-6)
        let m = e.takePeaks(trackCount: 1)
        XCTAssertGreaterThan(m.tracks[0], 0.001, "the track's meter moved")
        XCTAssertEqual(m.recording, 0)
        XCTAssertEqual(e.takePeaks(trackCount: 1).tracks[0], 0, "reading clears it")
    }

    func testHardLeftSilencesTheRight() throws {
        let e = try engine()
        e.setTrackPan(track: 0, -1)
        let p = render(e, seconds: 0.5)
        XCTAssertGreaterThan(p.l, 0.001)
        XCTAssertEqual(p.r, 0, accuracy: 1e-7)
    }
}
