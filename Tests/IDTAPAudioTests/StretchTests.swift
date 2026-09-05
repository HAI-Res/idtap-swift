import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

/// The recording path through Signalsmith Stretch: speed changes must keep pitch, transposition
/// must move it, and unity speed must stay the plain sample-exact copy.
final class StretchTests: XCTestCase {
    private let sr = 48_000.0

    /// Feeds a 440 Hz tone into the engine's recording ring the way RecordingStreamer does
    /// (honouring `wanted_position` after seeks) while rendering `seconds` of output.
    private func renderTone(speed: Double, cents: Double, seconds: Double, toneHz: Double = 440) throws -> [Float] {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: Score(duration: 30))
        let h = e.rawHandle
        let totalFrames = Int64(sr * 30)
        idtap_engine_recording_set_length(h, totalFrames)
        var pushed: Int64 = 0
        var chunk = [Float](repeating: 0, count: 2048)
        func pushMore() {
            while idtap_engine_recording_writable(h) >= 1024, pushed < totalFrames {
                for i in 0..<1024 {
                    let v = Float(sin(2 * Double.pi * toneHz * Double(pushed + Int64(i)) / sr)) * 0.5
                    chunk[2 * i] = v
                    chunk[2 * i + 1] = v
                }
                let accepted = chunk.withUnsafeBufferPointer {
                    idtap_engine_recording_push(h, $0.baseAddress, 1024, pushed)
                }
                if accepted <= 0 { break }
                pushed += Int64(accepted)
            }
        }
        e.speed = speed
        e.transpositionCents = cents
        e.setRecordingGain(1)
        e.setMasterGain(1)
        pushMore()
        e.seek(to: 0)
        e.play()
        var out: [Float] = []
        out.reserveCapacity(Int(seconds * sr))
        var l = [Float](repeating: 0, count: 256)
        var r = [Float](repeating: 0, count: 256)
        while out.count < Int(seconds * sr) {
            let wanted = idtap_engine_recording_wanted_position(h)
            if wanted >= 0 { pushed = wanted }
            pushMore()
            e.render(left: &l, right: &r, frames: 256)
            out.append(contentsOf: l)
        }
        return out
    }

    func testUnitySpeedPassesTheToneThroughExactly() throws {
        let out = try renderTone(speed: 1, cents: 0, seconds: 1.5)
        let hz = spectralPeakHz(out, sampleRate: sr, from: 24_000, count: 32_768)
        XCTAssertEqual(hz, 440, accuracy: 1, "measured \(hz) Hz")
        XCTAssertEqual(peakLevel(Array(out[24_000...])), 0.5, accuracy: 0.02)
    }

    func testHalfSpeedKeepsThePitch() throws {
        let out = try renderTone(speed: 0.5, cents: 0, seconds: 2.5)
        XCTAssertTrue(out.allSatisfy { $0.isFinite })
        let hz = spectralPeakHz(out, sampleRate: sr, from: 48_000, count: 32_768)
        XCTAssertEqual(hz, 440, accuracy: 6, "measured \(hz) Hz — varispeed would give 220")
        XCTAssertGreaterThan(peakLevel(Array(out[48_000...])), 0.15)
    }

    func testDoubleSpeedKeepsThePitch() throws {
        let out = try renderTone(speed: 2, cents: 0, seconds: 2.5)
        let hz = spectralPeakHz(out, sampleRate: sr, from: 48_000, count: 32_768)
        XCTAssertEqual(hz, 440, accuracy: 6, "measured \(hz) Hz — varispeed would give 880")
    }

    func testTranspositionMovesTheRecording() throws {
        let out = try renderTone(speed: 1, cents: 700, seconds: 2.5)
        let expected = 440 * pow(2, 7.0 / 12.0)
        let hz = spectralPeakHz(out, sampleRate: sr, from: 48_000, count: 32_768)
        XCTAssertEqual(hz, expected, accuracy: expected * 0.015, "measured \(hz) Hz, expected \(expected)")
    }

    func testStretchedRenderAdvancesMusicalTimeAtTheSpeed() throws {
        let e = try AudioEngine(sampleRate: sr)
        e.load(score: Score(duration: 30))
        idtap_engine_recording_set_length(e.rawHandle, Int64(sr * 30))
        e.speed = 0.5
        _ = e.renderOffline(duration: 2.0)
        XCTAssertEqual(e.musicalTime, 1.0, accuracy: 1e-6)
    }
}
