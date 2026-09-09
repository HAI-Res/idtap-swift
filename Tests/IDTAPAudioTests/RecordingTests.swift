// The recording path end to end: a file on disk, decoded on the I/O thread, through the ring,
// out of the render callback at the right musical position.
//
// The fixture is five seconds of tone that changes every second — 500, 1000, 2000, 3000,
// 4000 Hz — so the pitch of what comes out identifies where in the file the engine is reading.
// That is the only way to check a seek: a single tone would sound the same wherever it resumed.

import AVFoundation
import XCTest
import IDTAPDSP
import IDTAPScore
@testable import IDTAPAudio

final class RecordingTests: XCTestCase {

    private static let bandHz: [Double] = [500, 1000, 2000, 3000, 4000]

    /// Writes the fixture and returns its URL. One second per band, 48 kHz stereo float.
    private func writeFixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("idtap-recording-\(UUID().uuidString).wav")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw AudioEngineError.creationFailed
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let seconds = Self.bandHz.count
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000) else {
            throw AudioEngineError.creationFailed
        }
        for band in 0..<seconds {
            buffer.frameLength = 48_000
            let hz = Self.bandHz[band]
            for i in 0..<48_000 {
                let phase = 2.0 * Double.pi * hz * Double(i) / 48_000
                let s = Float(0.5 * sin(phase))
                buffer.floatChannelData![0][i] = s
                buffer.floatChannelData![1][i] = s
            }
            try file.write(from: buffer)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Renders `seconds` of output and returns the mono mix, without disturbing the transport.
    private func renderPlaying(_ e: AudioEngine, seconds: Double) -> [Float] {
        e.play()
        let out = e.renderOffline(duration: seconds, restart: false)
        e.pause()
        return out
    }

    /// Positions the engine and reads back which band of the fixture it is playing.
    ///
    /// The seek is published to the streaming thread by the first render call — which is a
    /// no-op for the transport because the engine is paused — and the streamer then re-seeks the
    /// file and refills. There is no signal to wait on for that (the ring may still be full of
    /// what was buffered before the seek, so its free space says nothing), so this settles for a
    /// generous pause and retries if the output is still silent. Decoding a WAV takes about a
    /// millisecond, so in practice the first attempt always wins.
    private func bandAfterSeeking(_ e: AudioEngine, to seconds: Double,
                                  file: StaticString = #filePath, line: UInt = #line) -> Double {
        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)
        for _ in 0..<4 {
            e.seek(to: seconds)
            e.render(left: &l, right: &r, frames: 512)
            Thread.sleep(forTimeInterval: 0.15)
            let out = renderPlaying(e, seconds: 0.4)
            if rms(out[...]) > 0.05 {
                return spectralPeakHz(out, sampleRate: 48_000, from: 4_800, count: 8_192,
                                      minHz: 200, maxHz: 8_000)
            }
        }
        XCTFail("nothing came out of the recording after seeking to \(seconds) s",
                file: file, line: line)
        return 0
    }

    /// The same positioning, but returning the level rather than the pitch.
    ///
    /// Measured over the second half of the render: if the streamer has not finished re-seeking
    /// when playback starts, the opening is silence, which would drag an RMS over the whole
    /// window down by an amount that depends on the machine rather than on the gain.
    private func levelAfterSeeking(_ e: AudioEngine, to seconds: Double) -> Double {
        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)
        e.seek(to: seconds)
        e.render(left: &l, right: &r, frames: 512)
        Thread.sleep(forTimeInterval: 0.15)
        let out = renderPlaying(e, seconds: 0.5)
        return rms(out[12_000..<24_000])
    }

    func testTheRecordingPlaysBackAndSeeksToTheRightPlace() async throws {
        let url = try writeFixture()
        let e = try AudioEngine(sampleRate: 48_000)
        try await e.loadRecording(url: url)
        XCTAssertEqual(e.recordingDuration ?? 0, 5.0, accuracy: 0.01)

        // Straight through from the top.
        XCTAssertEqual(bandAfterSeeking(e, to: 0.0), 500, accuracy: 20)
        // Forwards past what is buffered.
        XCTAssertEqual(bandAfterSeeking(e, to: 2.2), 2000, accuracy: 30)
        XCTAssertEqual(bandAfterSeeking(e, to: 4.2), 4000, accuracy: 40)
        // Backwards, which is the case that leaves the ring holding chunks from ahead of the
        // reader; before the ring learned to drop those it stalled here for good.
        XCTAssertEqual(bandAfterSeeking(e, to: 0.5), 500, accuracy: 20)
        XCTAssertEqual(bandAfterSeeking(e, to: 1.4), 1000, accuracy: 20)

        e.unloadRecording()
        XCTAssertNil(e.recordingDuration)
    }

    func testRecordingGainAndMuting() async throws {
        let url = try writeFixture()
        let e = try AudioEngine(sampleRate: 48_000)
        try await e.loadRecording(url: url)

        let full = levelAfterSeeking(e, to: 0)
        XCTAssertGreaterThan(full, 0.1, "the recording is not audible")

        e.setRecordingGain(0)
        let muted = levelAfterSeeking(e, to: 0)
        XCTAssertLessThan(muted, 1e-6, "muting the recording left \(muted)")

        e.setRecordingGain(0.25)
        let quarter = levelAfterSeeking(e, to: 0)
        XCTAssertEqual(quarter, full * 0.25, accuracy: full * 0.02,
                       "quarter gain gave \(quarter) against \(full)")
    }

    /// Loading a second recording must not play out what the first had buffered — the ring held
    /// 1.3 s of it. The second "file" is the same fixture opened at a 2 s offset, so at musical
    /// 0.4 s the first plays its 500 Hz band and the second its 2000 Hz band. No seek in
    /// between: the app loads and plays on, and a seek would have cleaned the ring by itself.
    func testLoadingAnotherRecordingDropsTheFirstOnesBuffer() async throws {
        let url = try writeFixture()
        let e = try AudioEngine(sampleRate: 48_000)
        try await e.loadRecording(url: url)
        XCTAssertEqual(bandAfterSeeking(e, to: 0.0), 500, accuracy: 20)   // transport now 0.4 s

        try await e.loadRecording(url: url, offsetSeconds: 2.0)
        var l = [Float](repeating: 0, count: 512)
        var r = [Float](repeating: 0, count: 512)
        e.render(left: &l, right: &r, frames: 512)   // publishes the transport to the streamer
        Thread.sleep(forTimeInterval: 0.15)
        let out = renderPlaying(e, seconds: 0.4)
        XCTAssertGreaterThan(rms(out[4_800...]), 0.05, "the second recording did not start")
        let hz = spectralPeakHz(out, sampleRate: 48_000, from: 4_800, count: 8_192, minHz: 200, maxHz: 8_000)
        XCTAssertEqual(hz, 2000, accuracy: 30, "the first recording is still coming out of the ring")
    }

    /// The excerpt window: musical time 0 is `offsetSeconds` into the file, and the recording
    /// ends after `lengthSeconds`.
    func testExcerptOffsetMapsMusicalTimeOntoTheFile() async throws {
        let url = try writeFixture()
        let e = try AudioEngine(sampleRate: 48_000)
        try await e.loadRecording(url: url, offsetSeconds: 2.0, lengthSeconds: 2.0)
        XCTAssertEqual(e.recordingDuration ?? 0, 2.0, accuracy: 0.01)
        // Musical 0 is file 2.0 s, which is the 2000 Hz band.
        XCTAssertEqual(bandAfterSeeking(e, to: 0.0), 2000, accuracy: 30)
        // Musical 1.2 s is file 3.2 s.
        XCTAssertEqual(bandAfterSeeking(e, to: 1.2), 3000, accuracy: 30)
    }
}
