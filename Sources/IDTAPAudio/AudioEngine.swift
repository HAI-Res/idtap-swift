// AudioEngine — Swift facade over the C engine. STUB SURFACE.
//
// The public API below is what the app builds against. The IDTAPAudio worker fills in the
// implementation (AVAudioEngine host, AVAudioFile streaming into the engine's ring, offline
// render). Do not change public signatures without telling the integrator; add, don't rename.

import Foundation
import IDTAPDSP
import IDTAPScore

public final class AudioEngine {
    public let sampleRate: Double
    private let handle: OpaquePointer

    public init(sampleRate: Double = 48_000, maxBlockFrames: Int32 = 1024) throws {
        precondition(idtap_dsp_abi_version() == IDTAP_DSP_ABI_VERSION, "IDTAPDSP ABI mismatch")
        guard let h = idtap_engine_create(sampleRate, maxBlockFrames) else {
            throw AudioEngineError.creationFailed
        }
        self.sampleRate = sampleRate
        self.handle = h
    }

    deinit { idtap_engine_destroy(handle) }

    // MARK: Score

    /// Compile the Score into the C representation and hand it to the engine. Copies.
    public func load(score: Score) {
        ScoreMarshal.withCScore(score) { cScore in
            idtap_engine_set_score(handle, cScore)
        }
    }

    // MARK: Recording

    /// Open the recording and start streaming it into the engine. Implemented by the worker
    /// (AVAudioFile on an I/O thread; Opus support to be verified — see PLAN.md spike 1).
    public func loadRecording(url: URL) async throws {
        throw AudioEngineError.notImplemented("loadRecording")
    }

    // MARK: Transport

    public func play() { idtap_engine_play(handle) }
    public func pause() { idtap_engine_pause(handle) }
    public func seek(to seconds: Double) { idtap_engine_seek(handle, seconds) }
    public var isPlaying: Bool { idtap_engine_is_playing(handle) != 0 }
    /// Musical time in seconds. Atomic read; safe to poll from a timer.
    public var musicalTime: Double { idtap_engine_musical_time(handle) }
    public var speed: Double = 1 { didSet { idtap_engine_set_speed(handle, speed) } }
    public var transpositionCents: Double = 0 { didSet { idtap_engine_set_transposition(handle, transpositionCents) } }
    public func setLoop(enabled: Bool, start: Double, end: Double) {
        idtap_engine_set_loop(handle, enabled ? 1 : 0, start, end)
    }

    // MARK: Mix

    public func setTrackGain(track: Int, string: Int? = nil, gain: Float) {
        idtap_engine_set_track_gain(handle, Int32(track), Int32(string ?? -1), gain)
    }
    public func setChikariGain(track: Int, gain: Float) { idtap_engine_set_chikari_gain(handle, Int32(track), gain) }
    public func setRecordingGain(_ gain: Float) { idtap_engine_set_recording_gain(handle, gain) }
    public func setMetronome(enabled: Bool) { idtap_engine_set_metronome_enabled(handle, enabled ? 1 : 0) }
    public func setMetronomeGain(_ gain: Float) { idtap_engine_set_metronome_gain(handle, gain) }
    public func setTuningGain(degree: Int, gain: Float) { idtap_engine_set_tuning_gain(handle, Int32(degree), gain) }
    public func setMasterGain(_ gain: Float) { idtap_engine_set_master_gain(handle, gain) }
    public func audition(instrument: ScoreInstrument, frequency: Double, duration: Double = 0.5) {
        idtap_engine_audition(handle, instrument.rawValue, frequency, duration)
    }
    public var peakLevel: Float { idtap_engine_peak_level(handle) }

    // MARK: Vowels

    /// Index of a transcription vowel letter in the engine's formant table, or nil if unknown.
    /// Core uses this to fill `ScoreSegment.vowel`; the table itself lives in IDTAPDSP.
    public static func vowelIndex(for vowel: String) -> Int32? {
        let i = vowel.withCString { idtap_vowel_index($0) }
        return i < 0 ? nil : i
    }

    // MARK: Device output

    /// Attach to the default output device and start the audio thread. Worker implements with
    /// AVAudioEngine + AVAudioSourceNode.
    public func startOutput() throws { throw AudioEngineError.notImplemented("startOutput") }
    public func stopOutput() {}

    // MARK: Offline

    /// Render `duration` seconds of the score (no recording) to mono samples. Used by tests and
    /// by the synth-conformance harness. Runs the same render path as the device.
    ///
    /// `restart` seeks to zero and starts the transport first, which is what a one-shot render
    /// wants; pass false to continue from wherever the transport already is.
    public func renderOffline(duration: Double, blockFrames: Int = 512, restart: Bool = true) -> [Float] {
        let total = Int(duration * sampleRate)
        var out = [Float](repeating: 0, count: total)
        var l = [Float](repeating: 0, count: blockFrames)
        var r = [Float](repeating: 0, count: blockFrames)
        if restart {
            idtap_engine_seek(handle, 0)
            idtap_engine_play(handle)
        }
        var written = 0
        while written < total {
            let n = min(blockFrames, total - written)
            render(left: &l, right: &r, frames: n)
            for i in 0..<n { out[written + i] = 0.5 * (l[i] + r[i]) }
            written += n
        }
        if restart { idtap_engine_pause(handle) }
        return out
    }

    /// One render call into caller-owned buffers, with the transport left alone. This is exactly
    /// what the device callback does; the offline renderer above is a loop around it. Allocates
    /// nothing, so it is also what the real-time-safety test measures.
    /// The opaque C handle, for the render block and for tests that call the ABI directly.
    public var rawHandle: OpaquePointer { handle }

    /// The bare call, for callers that already hold pinned buffers — the AVAudioSourceNode
    /// render block and the real-time-safety test.
    public func renderRaw(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ frames: Int) {
        idtap_engine_render(handle, left, right, Int32(frames))
    }

    public func render(left: inout [Float], right: inout [Float], frames: Int) {
        precondition(left.count >= frames && right.count >= frames)
        left.withUnsafeMutableBufferPointer { lp in
            right.withUnsafeMutableBufferPointer { rp in
                idtap_engine_render(handle, lp.baseAddress, rp.baseAddress, Int32(frames))
            }
        }
    }
}

public enum AudioEngineError: Error {
    case creationFailed
    case notImplemented(String)
    case unsupportedFile(String)
}
