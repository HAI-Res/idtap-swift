// VocalStreamer — the vocal tracks' voice, rendered ahead of the playhead into the engine.
//
// The voice is IDTAP's Klatt voice (HAI-Res/idtap-klatt, the IdtapKlatt binary target), the one the web
// app and the Python client use. It is not a real-time voice the engine can run a sub-block at a time: its
// front end turns a whole vocal track (VocalPart) into control rows, and a Singer plays them from any
// musical time at any speed and transposition. So each vocal track has a Singer here, and this class keeps
// about a third of a second of its output in the engine's ring for that track (idtap_dsp.h, "Vocal tracks").
//
// The engine says which stretch of playback it is in (idtap_engine_vocal_state): a generation, bumped at
// every jump or rate change, with where it starts, the speed, the transposition and the loop. `pump`
// follows it: on a new generation every Singer seeks and starts again; within one it renders on, and at
// the loop's end it starts the next pass at the loop's start, as the engine will.
//
// Threads: `pump` runs on the streamer's own thread while a device is attached, and is called by the
// offline render loop otherwise; never both (`pumpLock`). Singers are built on whatever thread calls
// `install` and used only inside `pump`.

import Foundation
import IDTAPDSP
import IDTAPScore
import IdtapKlatt

final class VocalStreamer {
    static let voiceRate = 44_100.0
    private static let chunk = 512

    private let handle: OpaquePointer
    private let sampleRate: Double

    /// A set of Singers, one per vocal track, made from one state of the score and the voice presets.
    private final class SingerSet {
        var singers: [Int: OpaquePointer] = [:]
        deinit { for s in singers.values { idtap_klatt_sing_free(s) } }
    }
    private let setsLock = NSLock()
    private var sets: [UInt32: SingerSet] = [:]

    /// One track's stream within the current generation.
    private struct Stream {
        var singer: OpaquePointer
        var pass: UInt32 = 0
        var position: Int64 = 0            // output frames of this pass already pushed
        var passFrames: Int64? = nil       // output frames in this pass, when it ends at the loop's end
        var passStartFrames = 0.0          // musical (engine) frames where this pass starts
        // resampler (voice rate → engine rate), cubic through four voice samples
        var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0, frac = 0.0
        var source = [Double](repeating: 0, count: 256)
        var sourceIdx = 256
    }
    private let pumpLock = NSLock()
    private var generation: UInt32 = 0
    private var current: SingerSet?
    private var state = idtap_vocal_state()
    private var streams: [Int: Stream] = [:]
    private var out = [Float](repeating: 0, count: VocalStreamer.chunk)

    private var thread: Thread?
    private var stopFlag = ManagedAtomicFlag()

    init(handle: OpaquePointer, sampleRate: Double) {
        self.handle = handle
        self.sampleRate = sampleRate
    }

    deinit { stop() }

    // MARK: Singers

    /// The crate's `sing::Track` JSON for a part and a voice preset.
    static func trackJSON(_ part: VocalPart, voice: VocalVoice?) throws -> Data {
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(part)) as? [String: Any] ?? [:]
        if let v = voice, v != .neutral {
            obj["voice"] = ["open_phase": v.openPhase, "tilt_db": v.tiltDb, "tract_scale": v.tractScale,
                            "bandwidth_scale": v.bandwidthScale]
        }
        return try JSONSerialization.data(withJSONObject: obj)
    }

    static func makeSinger(_ part: VocalPart, voice: VocalVoice?) -> OpaquePointer? {
        guard part.f0.count >= 2, let json = try? trackJSON(part, voice: voice) else { return nil }
        return json.withUnsafeBytes { raw in
            idtap_klatt_sing_new(raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }
    }

    static func lastError() -> String {
        var buf = [UInt8](repeating: 0, count: 512)
        let n = idtap_klatt_last_error(&buf, buf.count)
        return String(decoding: buf.prefix(n), as: UTF8.self)
    }

    /// Builds the Singers for `parts` (slow for a long piece: the whole track's rows) and files them under
    /// `serial`. The engine starts playing them when it is told to restart with that serial.
    func install(serial: UInt32, parts: [Int: VocalPart], voices: [Int: VocalVoice]) {
        let set = SingerSet()
        for (track, part) in parts {
            if let s = VocalStreamer.makeSinger(part, voice: voices[track]) { set.singers[track] = s }
        }
        setsLock.lock()
        sets[serial] = set
        setsLock.unlock()
    }

    // MARK: Pump

    func start() {
        guard thread == nil else { return }
        let flag = ManagedAtomicFlag()
        stopFlag = flag
        let t = Thread { [weak self] in
            while !flag.isSet, let self {
                self.pump()
                usleep(4000)
            }
        }
        t.name = "idtap.vocal"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    func stop() {
        stopFlag.set()
        thread = nil
        pumpLock.lock()      // wait out a pump in progress
        pumpLock.unlock()
    }

    /// Fill every vocal track's ring for the engine's current stretch of playback.
    func pump() {
        pumpLock.lock()
        defer { pumpLock.unlock() }
        var st = idtap_vocal_state()
        idtap_engine_vocal_state(handle, &st)
        guard st.generation != 0 else { return }
        if st.generation != generation {
            generation = st.generation
            state = st
            setsLock.lock()
            current = sets[st.serial]
            for k in sets.keys where k < st.serial { sets[k] = nil }     // superseded: freed here, off the audio thread
            setsLock.unlock()
            streams = [:]
            for (track, singer) in current?.singers ?? [:] {
                var s = Stream(singer: singer)
                beginPass(&s, atFrames: st.start * sampleRate)
                streams[track] = s
            }
        }
        for track in streams.keys.sorted() {
            guard var s = streams[track] else { continue }
            while Int(idtap_engine_vocal_writable(handle, Int32(track))) >= VocalStreamer.chunk {
                var n = VocalStreamer.chunk
                if let total = s.passFrames { n = min(n, Int(total - s.position)) }
                if n > 0 {
                    render(&s, frames: n)
                    let pushed = out.withUnsafeBufferPointer {
                        idtap_engine_vocal_push(handle, Int32(track), $0.baseAddress, Int32(n), generation, s.pass, s.position)
                    }
                    s.position += Int64(pushed)
                    if Int(pushed) < n { break }
                }
                if let total = s.passFrames, s.position >= total {
                    // the loop wraps here: the next pass starts at the loop's start, plus what the last
                    // frame overshot the end by (idtap_engine_render's own arithmetic)
                    let loopStart = (state.loop_start * sampleRate).rounded(), loopEnd = (state.loop_end * sampleRate).rounded()
                    let over = s.passStartFrames + Double(total) * state.speed - loopEnd
                    s.pass += 1
                    s.position = 0
                    beginPass(&s, atFrames: loopStart + max(over, 0))
                }
            }
            streams[track] = s
        }
    }

    private func beginPass(_ s: inout Stream, atFrames m0: Double) {
        s.passStartFrames = m0
        idtap_klatt_sing_set_rate(s.singer, state.speed, state.ratio)
        idtap_klatt_sing_seek(s.singer, m0 / sampleRate)
        s.s0 = 0; s.s1 = 0; s.s2 = 0; s.s3 = 0; s.frac = 0
        s.sourceIdx = s.source.count
        // prime the interpolator so the first output frame is the voice's first sample
        s.s2 = next(&s); s.s3 = next(&s)
        s.passFrames = nil
        let loopEnd = (state.loop_end * sampleRate).rounded()
        if state.loop_enabled != 0, m0 < loopEnd {
            s.passFrames = max(1, Int64(((loopEnd - m0) / state.speed - 1e-9).rounded(.up)))
        }
    }

    private func next(_ s: inout Stream) -> Double {
        if s.sourceIdx >= s.source.count {
            let singer = s.singer
            s.source.withUnsafeMutableBufferPointer { _ = idtap_klatt_sing_render(singer, $0.baseAddress, $0.count) }
            s.sourceIdx = 0
        }
        defer { s.sourceIdx += 1 }
        return s.source[s.sourceIdx]
    }

    /// The next `frames` output frames of a stream into `out`.
    private func render(_ s: inout Stream, frames: Int) {
        let step = VocalStreamer.voiceRate / sampleRate
        for i in 0..<frames {
            s.frac += step
            while s.frac >= 1 {
                s.frac -= 1
                s.s0 = s.s1; s.s1 = s.s2; s.s2 = s.s3; s.s3 = next(&s)
            }
            // Catmull-Rom between s1 and s2
            let t = s.frac
            let a = -0.5 * s.s0 + 1.5 * s.s1 - 1.5 * s.s2 + 0.5 * s.s3
            let b = s.s0 - 2.5 * s.s1 + 2 * s.s2 - 0.5 * s.s3
            let c = -0.5 * s.s0 + 0.5 * s.s2
            out[i] = Float(((a * t + b) * t + c) * t + s.s1)
        }
    }

    // MARK: One-shot

    /// A whole part rendered at the engine's rate (an audition clip).
    static func renderClip(_ part: VocalPart, voice: VocalVoice?, sampleRate: Double) -> [Float] {
        guard let singer = makeSinger(part, voice: voice) else { return [] }
        defer { idtap_klatt_sing_free(singer) }
        let seconds = Double(part.f0.count - 1) / VocalPart.frameRate
        var src = [Double](repeating: 0, count: Int(seconds * voiceRate) + 1)
        src.withUnsafeMutableBufferPointer { _ = idtap_klatt_sing_render(singer, $0.baseAddress, $0.count) }
        let n = Int(seconds * sampleRate)
        var y = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let x = Double(i) * voiceRate / sampleRate, j = min(Int(x), src.count - 2), f = x - Double(j)
            y[i] = Float(src[j] * (1 - f) + src[j + 1] * f)
        }
        return y
    }
}
