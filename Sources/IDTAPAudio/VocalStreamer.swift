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
// `install` and used only inside `pump`. `stop` returns when the thread has exited, so the engine can be
// destroyed after it.

import Foundation
import IDTAPDSP
import IDTAPScore
import IdtapKlatt
import os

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

    /// The control rows last built for each track, with what they were built from. Building a track's rows
    /// is the slow part (its whole length through the voice's front end); a Singer over rows that exist is a
    /// copy. So an edit to one track, or a preset on one, does not rebuild the others.
    private struct Rows {
        var part: VocalPart
        var voice: VocalVoice
        var rows: [Double]
        var frames: Int
    }
    private let rowsLock = NSLock()
    private var rowsCache: [Int: Rows] = [:]
    /// Tracks whose rows were built (not reused) by the last `install`: for tests.
    private(set) var lastBuilt: Set<Int> = []
    /// Tests: called at each `install`.
    var onInstall: (() -> Void)?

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

    private let threadLock = NSLock()
    private var thread: Thread?
    private var stopFlag = ManagedAtomicFlag()
    /// Left by the pump thread as it exits (the last one started). Also read by tests.
    private(set) var threadExited = DispatchGroup()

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

    private static let log = Logger(subsystem: "edu.mit.idtap", category: "vocal")

    /// A Singer for a part, or nil with the reason logged: a track that cannot be sung is silent, which
    /// nothing else would explain.
    /// Drawn formants (VocalFormants) are not the front end's: it is given the part without them, and they
    /// go on the rows it makes.
    static func makeSinger(_ part: VocalPart, voice: VocalVoice?) -> OpaquePointer? {
        guard let base = makeBaseSinger(part.withoutFormantEdits(), voice: voice) else { return nil }
        guard part.hasFormantEdits, var r = rows(of: base) else { return base }
        idtap_klatt_sing_free(base)
        VocalFormants.apply(part, rows: &r.rows, frames: r.frames, tractScale: voice?.tractScale ?? 1)
        return singer(rows: r.rows, frames: r.frames, seed: part.seed)
    }

    /// A singer's rows, (70, frames) row-major; nil when it has none or they cannot be read.
    static func rows(of s: OpaquePointer) -> (rows: [Double], frames: Int)? {
        let frames = idtap_klatt_sing_frames(s)
        guard frames > 0 else { return nil }
        var rows = [Double](repeating: 0, count: VocalFormants.rowCount * frames)
        guard rows.withUnsafeMutableBufferPointer({ idtap_klatt_sing_rows(s, $0.baseAddress) }) == 0 else { return nil }
        return (rows, frames)
    }

    static func singer(rows: [Double], frames: Int, seed: Int) -> OpaquePointer? {
        rows.withUnsafeBufferPointer { idtap_klatt_sing_from_rows($0.baseAddress, frames, UInt32(clamping: max(seed, 0))) }
    }

    /// The voice's own rows for a part (its formant edits not applied): what the Formants panel measures.
    static func baseRows(_ part: VocalPart, voice: VocalVoice?) -> (rows: [Double], frames: Int)? {
        guard let s = makeBaseSinger(part.withoutFormantEdits(), voice: voice) else { return nil }
        defer { idtap_klatt_sing_free(s) }
        return rows(of: s)
    }

    private static func makeBaseSinger(_ part: VocalPart, voice: VocalVoice?) -> OpaquePointer? {
        guard part.f0.count >= 2 else { return nil }                    // an empty track: nothing to sing
        let json: Data
        do {
            json = try trackJSON(part.sanitized(), voice: voice)
        } catch {
            log.error("vocal track not sung: its JSON could not be written (\(String(describing: error), privacy: .public))")
            return nil
        }
        let singer = json.withUnsafeBytes { raw in
            idtap_klatt_sing_new(raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }
        if singer == nil { log.error("vocal track not sung: \(lastError(), privacy: .public)") }
        return singer
    }

    static func lastError() -> String {
        var buf = [UInt8](repeating: 0, count: 512)
        let n = idtap_klatt_last_error(&buf, buf.count)
        return String(decoding: buf.prefix(n), as: UTF8.self)
    }

    /// Builds the Singers for `parts` (slow for a long piece: the whole track's rows, unless the track and
    /// its voice are as they were at the last build) and files them under `serial`. The engine starts playing
    /// them when it is told to restart with that serial. Any thread, one call at a time.
    func install(serial: UInt32, parts: [Int: VocalPart], voices: [Int: VocalVoice]) {
        onInstall?()
        let set = SingerSet()
        rowsLock.lock()
        var cache = rowsCache
        rowsLock.unlock()
        var built: Set<Int> = []
        for (track, full) in parts {
            let voice = voices[track] ?? .neutral
            // The cache holds the front end's rows, made without the formant edits; the edits are applied to
            // a copy each time, so changing them does not rebuild the track.
            let part = full.withoutFormantEdits()
            func singer(over c: Rows) -> OpaquePointer? {
                guard full.hasFormantEdits else { return VocalStreamer.singer(rows: c.rows, frames: c.frames, seed: part.seed) }
                var rows = c.rows
                VocalFormants.apply(full, rows: &rows, frames: c.frames, tractScale: voice.tractScale)
                return VocalStreamer.singer(rows: rows, frames: c.frames, seed: part.seed)
            }
            if let c = cache[track], c.voice == voice, c.part == part, let s = singer(over: c) {
                set.singers[track] = s
                continue
            }
            guard let base = VocalStreamer.makeBaseSinger(part, voice: voice) else { cache[track] = nil; continue }
            built.insert(track)
            if let r = VocalStreamer.rows(of: base) {
                let c = Rows(part: part, voice: voice, rows: r.rows, frames: r.frames)
                cache[track] = c
                if full.hasFormantEdits, let s = singer(over: c) {
                    idtap_klatt_sing_free(base)
                    set.singers[track] = s
                } else {
                    set.singers[track] = base
                }
            } else {
                cache[track] = nil
                set.singers[track] = base      // its rows could not be read: sung without the edits
            }
        }
        for track in cache.keys where parts[track] == nil { cache[track] = nil }
        rowsLock.lock()
        rowsCache = cache
        lastBuilt = built
        rowsLock.unlock()
        setsLock.lock()
        sets[serial] = set
        setsLock.unlock()
    }

    // MARK: Pump

    func start() {
        threadLock.lock()
        defer { threadLock.unlock() }
        guard thread == nil else { return }
        let flag = ManagedAtomicFlag(), exited = DispatchGroup()
        exited.enter()
        let t = Thread { [weak self] in
            // the streamer is held only for the length of a pump, so it can go away between two
            while self?.pump(unless: flag) == true { usleep(4000) }
            exited.leave()
        }
        t.name = "idtap.vocal"
        t.qualityOfService = .userInteractive
        thread = t
        stopFlag = flag
        threadExited = exited
        t.start()
    }

    /// Stops the pump thread and returns when it has left `pump` for good: the caller may then destroy the
    /// engine. Harmless when the thread is not running, and from the thread itself (which is then on its
    /// way out and is not waited for).
    func stop() {
        threadLock.lock()
        let t = thread, exited = threadExited
        thread = nil
        stopFlag.set()
        threadLock.unlock()
        guard let t, Thread.current !== t else { return }
        exited.wait()
    }

    /// The thread's pump: false once it has been told to stop. The flag is read under `pumpLock`, so after
    /// `stop` has set it no pump touches the engine.
    private func pump(unless flag: ManagedAtomicFlag) -> Bool {
        pumpLock.lock()
        defer { pumpLock.unlock() }
        if flag.isSet { return false }
        pumpLocked()
        return true
    }

    /// Fill every vocal track's ring for the engine's current stretch of playback.
    func pump() {
        pumpLock.lock()
        defer { pumpLock.unlock() }
        pumpLocked()
    }

    private func pumpLocked() {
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
            while Int(idtap_engine_vocal_writable(handle, Int32(track), generation)) >= VocalStreamer.chunk {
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
