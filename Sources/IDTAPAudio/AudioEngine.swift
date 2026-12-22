// AudioEngine — Swift facade over the C engine.
//
// Swift's share of the work is small and deliberately so: hand the device's render callback
// straight to idtap_engine_render, decode the recording on a thread of its own into the
// engine's ring, and marshal a Score across the ABI. Everything with a sample clock in it is on
// the other side of that boundary.
//
// The public surface is what the app builds against. Add, don't rename.

import AVFoundation
import Foundation
import IDTAPDSP
import IDTAPScore

public final class AudioEngine {
    public let sampleRate: Double
    private let handle: OpaquePointer
    private var streamer: RecordingStreamer?
    private var avEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var outputFormat: AVAudioFormat?
    private var configurationObserver: NSObjectProtocol?
    /// Bumped by each device change, so an older retry gives way to a newer one.
    private var restartGeneration = 0
    /// Duration of the loaded recording in seconds, nil when none is loaded.
    public private(set) var recordingDuration: Double?
    /// The vocal tracks' voice (VocalStreamer): what each sings, in whose voice, and which build of
    /// the Singers the engine was last told to play.
    let vocal: VocalStreamer
    private var vocalParts: [Int: VocalPart] = [:]
    private var vocalVoices: [Int: VocalVoice] = [:]
    private var vocalInstruments: [ScoreInstrument] = []
    private var vocalSerial: UInt32 = 0
    private let vocalQueue = DispatchQueue(label: "idtap.vocal.build", qos: .userInitiated)
    /// The serial of the newest build asked for; read by queued builds to skip ones already superseded.
    private let vocalWanted = LockedSerial()
    /// Tests: take the background path a running device takes, without a device.
    var vocalBuildsInBackground = false
    /// Tests: wait until the queued builds are done; keep the build queue busy until `gate` is signalled.
    func waitForVocalBuilds() { vocalQueue.sync {} }
    func holdVocalBuilds(until gate: DispatchSemaphore) { vocalQueue.async { gate.wait() } }

    public init(sampleRate: Double = 48_000, maxBlockFrames: Int32 = 1024) throws {
        precondition(idtap_dsp_abi_version() == IDTAP_DSP_ABI_VERSION, "IDTAPDSP ABI mismatch")
        guard let h = idtap_engine_create(sampleRate, maxBlockFrames) else {
            throw AudioEngineError.creationFailed
        }
        self.sampleRate = sampleRate
        self.handle = h
        self.vocal = VocalStreamer(handle: h, sampleRate: sampleRate)
    }

    deinit {
        stopOutput()
        vocal.stop()
        streamer?.stop()
        idtap_engine_destroy(handle)
    }

    // MARK: Score

    /// Compile the Score into the C representation and hand it to the engine. Copies.
    public func load(score: Score) {
        ScoreMarshal.withCScore(score) { cScore in
            idtap_engine_set_score(handle, cScore)
        }
        // The vocal tracks are sung by the Klatt voice from the whole track, not from the segments.
        var parts: [Int: VocalPart] = [:]
        for (i, track) in score.tracks.enumerated() where track.isVocal {
            // sanitized: a frame or a time that is not a number would otherwise cost the track its voice
            parts[i] = (track.vocal ?? VocalPart(segments: track.strings.first?.segments ?? [], duration: score.duration,
                                                 female: track.instrument == .vocalFemale, seed: i)).sanitized()
        }
        let instruments = score.tracks.map(\.instrument)
        let reshaped = instruments != vocalInstruments
        vocalInstruments = instruments
        if parts != vocalParts || reshaped {
            vocalParts = parts
            rebuildVocal(silenceFirst: reshaped)
        }
    }

    /// Build the Singers for the vocal tracks as they are now and have the engine switch to them. While
    /// a device is playing this happens in the background (a long piece takes a few hundred
    /// milliseconds) and the voice sings the previous version until it is ready; offline it is done
    /// before returning.
    private func rebuildVocal(silenceFirst: Bool = false) {
        if silenceFirst {
            // a different piece or track layout: nothing of the old voice may sing over the new score,
            // so a reset (what is queued is dropped), not a restart (which plays it out)
            vocalSerial += 1
            vocal.install(serial: vocalSerial, parts: [:], voices: [:])
            idtap_engine_vocal_reset(handle, vocalSerial)
        }
        vocalSerial += 1
        let serial = vocalSerial, parts = vocalParts, voices = vocalVoices, handle = self.handle
        vocalWanted.set(serial)
        if isOutputRunning || vocalBuildsInBackground {
            vocalQueue.async { [weak self] in
                // a burst of edits queues one build each; only the newest is worth making
                guard let self, self.vocalWanted.get() == serial else { return }
                self.vocal.install(serial: serial, parts: parts, voices: voices)
                DispatchQueue.main.async { [weak self] in
                    // the engine takes control calls from one thread; a newer build supersedes this one
                    guard let self, serial == self.vocalSerial else { return }
                    idtap_engine_vocal_restart(handle, serial)
                }
            }
        } else {
            vocal.install(serial: serial, parts: parts, voices: voices)
            idtap_engine_vocal_restart(handle, serial)
        }
    }

    // MARK: Recording

    /// Open the recording and start streaming it into the engine's ring from a dedicated
    /// thread. Ogg Opus, mp3 and wav all open through AVAudioFile — verified against real
    /// .opus transcriptions, so no codec is vendored. Throws `.unsupportedFile` when
    /// AVAudioFile cannot read it.
    ///
    /// `offsetSeconds`/`lengthSeconds` map the piece's excerpt onto the file: musical time 0 is
    /// `offsetSeconds` into the recording, and playback stops after `lengthSeconds`.
    public func loadRecording(url: URL, offsetSeconds: Double = 0, lengthSeconds: Double? = nil) async throws {
        streamer?.stop()
        streamer = nil
        let s = try RecordingStreamer(url: url, handle: handle, engineRate: sampleRate,
                                      offsetSeconds: offsetSeconds, lengthSeconds: lengthSeconds)
        recordingDuration = Double(s.lengthFrames) / sampleRate
        s.start()
        streamer = s
    }

    /// Stop streaming and forget the recording. The synths keep playing.
    public func unloadRecording() {
        streamer?.stop()
        streamer = nil
        recordingDuration = nil
    }

    /// Length of the loaded recording in engine frames, or nil when none is loaded.
    public var recordingLengthFrames: Int64? { streamer?.lengthFrames }

    /// The recording's own format, for the UI to report. Nil when none is loaded.
    public var recordingSourceFormat: AVAudioFormat? { streamer?.sourceFormat }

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
    /// The vocal voice of a track (a voice preset; `.neutral` is the default voice).
    public func setVoice(track: Int, _ v: VocalVoice) {
        // A NaN or infinite parameter (a damaged preset) would silence the track: keep the voice it has.
        guard [v.openPhase, v.tiltDb, v.tractScale, v.bandwidthScale].allSatisfy(\.isFinite) else { return }
        guard (vocalVoices[track] ?? .neutral) != v else { return }
        vocalVoices[track] = v
        if vocalParts[track] != nil { rebuildVocal() }
    }
    public func setRecordingGain(_ gain: Float) { idtap_engine_set_recording_gain(handle, gain) }
    /// Pan, -1 (left) … 1 (right).
    public func setTrackPan(track: Int, _ pan: Float) { idtap_engine_set_track_pan(handle, Int32(track), pan) }
    public func setRecordingPan(_ pan: Float) { idtap_engine_set_recording_pan(handle, pan) }
    /// The channel meters: each track's and the recording's highest peak (linear, before the
    /// master gain) since the last call.
    public func takePeaks(trackCount: Int) -> (tracks: [Float], recording: Float) {
        var tracks = [Float](repeating: 0, count: max(trackCount, 0))
        var rec: Float = 0
        tracks.withUnsafeMutableBufferPointer { idtap_engine_take_peaks(handle, $0.baseAddress, Int32($0.count), &rec) }
        return (tracks, rec)
    }
    public func setMetronome(enabled: Bool) { idtap_engine_set_metronome_enabled(handle, enabled ? 1 : 0) }
    public func setMetronomeGain(_ gain: Float) { idtap_engine_set_metronome_gain(handle, gain) }
    public func setTuningGain(degree: Int, gain: Float) { idtap_engine_set_tuning_gain(handle, Int32(degree), gain) }
    public func setMasterGain(_ gain: Float) { idtap_engine_set_master_gain(handle, gain) }
    public func audition(instrument: ScoreInstrument, frequency: Double, duration: Double = 0.5) {
        guard instrument == .vocalMale || instrument == .vocalFemale else {
            idtap_engine_audition(handle, instrument.rawValue, frequency, duration)
            return
        }
        // The vocal voice: one steady `a` at this pitch, in the voice of the first track of this
        // instrument (its preset, if it has one), rendered here and played as a clip.
        let seconds = duration > 0 ? duration : 0.5
        let n = VocalPart.frameCount(duration: seconds)
        let hz = frequency * pow(2, transpositionCents / 1200)
        let part = VocalPart(f0: [Double](repeating: hz, count: n), gain: [Double](repeating: 1, count: n),
                             spans: [VocalSpan(start: 0, end: seconds, vowel: "a")], female: instrument == .vocalFemale)
        let track = vocalInstruments.firstIndex(of: instrument)
        var clip = VocalStreamer.renderClip(part, voice: track.flatMap { vocalVoices[$0] }, sampleRate: sampleRate)
        let fade = min(Int(0.01 * sampleRate), clip.count / 2)
        for i in 0..<fade {
            let g = Float(i) / Float(fade)
            clip[i] *= g
            clip[clip.count - 1 - i] *= g
        }
        clip.withUnsafeBufferPointer { idtap_engine_audition_pcm(handle, $0.baseAddress, Int32($0.count)) }
    }
    public var peakLevel: Float { idtap_engine_peak_level(handle) }

    // MARK: Formants panel

    /// The Klatt voice's own control rows for a vocal part ((70, frames) row-major, formant edits not
    /// applied), in the voice of `track`. Fast for a few seconds; call it off the main thread for more.
    public func vocalBaseRows(_ part: VocalPart, track: Int) -> (rows: [Double], frames: Int)? {
        VocalStreamer.baseRows(part, voice: vocalVoices[track])
    }

    /// A vocal part sung offline (its formant and consonant edits applied) in the voice of `track`, mono at
    /// the engine's rate: for the app's checks.
    public func renderVocal(_ part: VocalPart, track: Int) -> [Float] {
        VocalStreamer.renderClip(part, voice: vocalVoices[track], sampleRate: sampleRate)
    }

    /// Plays a vocal part (its formant edits applied) in the voice of `track`, as an audition clip over
    /// whatever is playing.
    public func auditionVocal(_ part: VocalPart, track: Int) {
        var part = part
        let ratio = pow(2, transpositionCents / 1200)
        if ratio != 1 { part.f0 = part.f0.map { $0 * ratio } }
        var clip = VocalStreamer.renderClip(part, voice: vocalVoices[track], sampleRate: sampleRate)
        guard !clip.isEmpty else { return }
        let fade = min(Int(0.01 * sampleRate), clip.count / 2)
        for i in 0..<fade {
            let g = Float(i) / Float(fade)
            clip[i] *= g
            clip[clip.count - 1 - i] *= g
        }
        clip.withUnsafeBufferPointer { idtap_engine_audition_pcm(handle, $0.baseAddress, Int32($0.count)) }
    }

    // MARK: Vowels

    /// Index of a vowel label in `VocalPart.allVowelNames` (what `ScoreSegment.vowel` holds), or nil.
    public static func vowelIndex(for vowel: String) -> Int32? {
        VocalPart.allVowelNames.firstIndex(of: vowel).map(Int32.init)
    }

    // MARK: Device output

    /// Attach to the default output device and start the audio thread.
    ///
    /// AVAudioEngine supplies the device and nothing else: the source node's render block calls
    /// straight into the C engine and captures only the opaque handle, so nothing on the audio
    /// thread touches a Swift object or its reference count.
    public func startOutput() throws {
        if avEngine != nil { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setPreferredSampleRate(sampleRate)
        try session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)
        #endif
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw AudioEngineError.creationFailed
        }
        let handle = self.handle
        // De-interleaved Float32 planes straight from the engine; the ABL pointers are the
        // destination, so there is nothing to copy and nothing to allocate.
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard buffers.count >= 2,
                  let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            idtap_engine_render(handle, l, r, Int32(frameCount))
            return noErr
        }
        let engine = AVAudioEngine()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        avEngine = engine
        sourceNode = node
        outputFormat = format
        vocal.start()
        // When the output device changes (headphones in or out, a different interface chosen, the
        // device's sample rate changed), AVAudioEngine stops itself and posts this. Without an
        // answer the transport runs on with nothing pulling audio.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.restartOutputAfterDeviceChange() }
    }

    /// Reconnect to the (new) output device and start again. The C engine's transport is untouched,
    /// so playback continues from where it was. The new device may not be ready at once, so a
    /// failed start is tried again a few times.
    private func restartOutputAfterDeviceChange(attempt: Int = 0, generation: Int? = nil) {
        if generation == nil { restartGeneration += 1 }
        let generation = generation ?? restartGeneration
        guard generation == restartGeneration, let engine = avEngine, let node = sourceNode, let format = outputFormat else { return }
        if engine.isRunning { return }
        // the mixer's output follows the new device's format; our side stays at the engine's rate
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            guard attempt < 8 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 * Double(attempt + 1)) { [weak self] in
                self?.restartOutputAfterDeviceChange(attempt: attempt + 1, generation: generation)
            }
        }
    }

    public func stopOutput() {
        guard let engine = avEngine else { return }
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        restartGeneration += 1
        vocal.stop()
        engine.stop()
        if let node = sourceNode { engine.detach(node) }
        avEngine = nil
        sourceNode = nil
    }

    public var isOutputRunning: Bool { avEngine?.isRunning ?? false }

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
                guard avEngine == nil else {
                    idtap_engine_render(handle, lp.baseAddress, rp.baseAddress, Int32(frames))
                    return
                }
                // No device, so no vocal thread: apply the control calls made so far and render the
                // voice ahead here. A pump fills the ring about 7000 frames ahead, so a longer call is
                // rendered in pieces with a pump before each.
                var done = 0
                repeat {
                    let n = min(frames - done, AudioEngine.offlinePieceFrames)
                    idtap_engine_process_commands(handle)
                    vocal.pump()
                    idtap_engine_render(handle, lp.baseAddress.map { $0 + done }, rp.baseAddress.map { $0 + done }, Int32(n))
                    done += n
                } while done < frames
            }
        }
    }
    /// Frames rendered offline between two pumps of the voice: within what one pump leaves in the ring.
    private static let offlinePieceFrames = 4096
}

public enum AudioEngineError: Error {
    case creationFailed
    case notImplemented(String)
    case unsupportedFile(String)
}

/// A serial number read and written from more than one thread.
final class LockedSerial: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt32 = 0
    func set(_ v: UInt32) { lock.lock(); value = v; lock.unlock() }
    func get() -> UInt32 { lock.lock(); defer { lock.unlock() }; return value }
}
