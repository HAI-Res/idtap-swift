import Foundation
import Observation
import IDTAPAPI
import IDTAPAudio
import IDTAPCanvas
import IDTAPScore

/// One open transcription: its piece, media, engine, viewport and transport state.
/// The playhead is driven by a coarse timer that reads the engine's atomic musical time —
/// never by a display link — so on-screen updates happen at a rate the user chose.
@Observable
@MainActor
final class DocumentSession {
    let summary: TranscriptionSummary
    private let client: IDTAPClientProtocol
    private let pieces: PieceProvider

    // Loading
    var status = "Loading…"
    var loadError: String?
    var mediaProgress: Double = 0
    var isReady = false

    // Content
    var piece: LoadedPiece?
    var spectrogram: SpectrogramData?
    var melograph: MelographData?

    // View state
    var viewport = Viewport(timeStart: 0, timeEnd: 30, logFreqMin: 6.5, logFreqMax: 10.5)
    var playheadStyle: PlayheadStyle = .block
    var playheadTime: Double = 0
    var colormap = "viridis"
    var intensity: Double = 1
    var showSpectrogram = true
    var showMelograph = true
    var showSargamLines = true
    var showLabels = true
    var showPhonemes = true
    var showMeter = true
    var followPlayhead = true

    // Transport
    var isPlaying = false
    var speed: Double = 1 { didSet { engine?.speed = speed } }
    var transpositionCents: Double = 0 { didSet { engine?.transpositionCents = transpositionCents } }
    var loopEnabled = false { didSet { pushLoop() } }
    var loopStart: Double = 0 { didSet { pushLoop() } }
    var loopEnd: Double = 0 { didSet { pushLoop() } }
    var recordingGain: Float = 1 { didSet { engine?.setRecordingGain(recordingGain) } }
    var masterGain: Float = 0.8 { didSet { engine?.setMasterGain(masterGain) } }
    var metronomeEnabled = false { didSet { engine?.setMetronome(enabled: metronomeEnabled) } }
    var trackGains: [Int: Float] = [:]
    var secondStringGains: [Int: Float] = [:]
    var chikariGains: [Int: Float] = [:]
    var tuningGains: [Float] = []

    @ObservationIgnored private var engine: AudioEngine?
    @ObservationIgnored private var timer: Timer?

    init(summary: TranscriptionSummary, client: IDTAPClientProtocol, pieces: PieceProvider) {
        self.summary = summary
        self.client = client
        self.pieces = pieces
    }

    // MARK: Loading

    func load() async {
        do {
            status = "Fetching transcription…"
            let json = try await client.transcriptionJSON(id: summary.id)
            var rules: Data? = nil
            if let raga = summary.ragaName {
                rules = try? await client.ragaRulesJSON(name: raga)
            }
            status = "Decoding…"
            let loaded = try pieces.load(json: json, ragaRules: rules)
            piece = loaded
            viewport = Viewport(timeStart: 0, timeEnd: min(30, max(5, loaded.duration)),
                                logFreqMin: loaded.initialLogFreqRange.lowerBound,
                                logFreqMax: loaded.initialLogFreqRange.upperBound)
            tuningGains = Array(repeating: 0, count: loaded.score.tuningTones.count)
            for t in loaded.tracks {
                trackGains[t.id] = 1
                secondStringGains[t.id] = 1
                chikariGains[t.id] = 1
            }

            status = "Starting audio…"
            let engine = try AudioEngine()
            engine.load(score: loaded.score)
            engine.setMasterGain(masterGain)
            self.engine = engine

            if let audioID = summary.audioID {
                status = "Downloading media…"
                let media = try await client.media(audioID: audioID) { [weak self] p in
                    Task { @MainActor in self?.mediaProgress = p }
                }
                status = "Loading spectrogram…"
                let fileDuration = MediaLoaders.recordingDuration(of: media.audioURL) ?? loaded.duration
                let excerpt = loaded.excerpt
                let specDuration = excerpt.map { $0.end - $0.start } ?? fileDuration
                async let spec = MediaLoaders.spectrogram(from: media, duration: fileDuration)
                async let melo = MediaLoaders.melograph(from: media)
                if var sp = try? await spec {
                    if let ex = excerpt { sp = MediaLoaders.crop(sp, start: ex.start, end: ex.end, total: fileDuration) }
                    spectrogram = sp
                }
                if var me = try? await melo {
                    if let ex = excerpt { me = MediaLoaders.crop(me, start: ex.start, end: ex.end) }
                    melograph = me
                }
                status = "Opening recording…"
                do {
                    try await engine.loadRecording(url: media.audioURL,
                                                   offsetSeconds: excerpt?.start ?? 0,
                                                   lengthSeconds: excerpt.map { $0.end - $0.start })
                    if specDuration > loaded.duration { piece?.duration = specDuration }
                    if let d = engine.recordingDuration, d > (piece?.duration ?? 0) { piece?.duration = d }
                } catch {
                    status = "Recording unavailable (\(error)); synths only."
                }
            }
            try engine.startOutput()
            isReady = true
            status = "Ready"
            startTimer()
        } catch {
            loadError = "Could not open “\(summary.title)”: \(error.localizedDescription)"
        }
    }

    /// Attach a local audio file as the recording (demo/testing path; the normal path goes
    /// through the media cache in `load()`).
    var recordingDuration: Double? { engine?.recordingDuration }
    /// Engine musical time read directly (not the block-quantised `playheadTime`).
    var engineTime: Double { engine?.musicalTime ?? 0 }
    func attachRecording(url: URL) async throws {
        guard let engine else { throw AudioEngineError.notImplemented("engine not started") }
        try await engine.loadRecording(url: url)
    }

    func close() {
        timer?.invalidate()
        timer = nil
        engine?.pause()
        engine?.stopOutput()
        engine = nil
    }

    // MARK: Transport

    func togglePlay() {
        guard let engine else { return }
        if engine.isPlaying { engine.pause() } else { engine.play() }
        isPlaying = engine.isPlaying
        tick()
    }

    func seek(to t: Double) {
        guard let engine, let piece else { return }
        let clamped = min(max(0, t), piece.duration)
        engine.seek(to: clamped)
        playheadTime = clamped
        if followPlayhead { ensureVisible(clamped) }
    }

    func nudge(by seconds: Double) { seek(to: playheadTime + seconds) }

    private func pushLoop() {
        engine?.setLoop(enabled: loopEnabled && loopEnd > loopStart, start: loopStart, end: loopEnd)
    }

    func setTrackGain(_ track: Int, _ g: Float) { trackGains[track] = g; engine?.setTrackGain(track: track, string: 0, gain: g) }
    func setSecondStringGain(_ track: Int, _ g: Float) { secondStringGains[track] = g; engine?.setTrackGain(track: track, string: 1, gain: g) }
    func setChikariGain(_ track: Int, _ g: Float) { chikariGains[track] = g; engine?.setChikariGain(track: track, gain: g) }
    func setTuningGain(_ degree: Int, _ g: Float) {
        guard degree < tuningGains.count else { return }
        tuningGains[degree] = g
        engine?.setTuningGain(degree: degree, gain: g)
    }
    func audition(track: Int, frequency: Double) {
        guard let inst = piece?.tracks.first(where: { $0.id == track })?.instrument else { return }
        engine?.audition(instrument: inst, frequency: frequency)
    }

    // MARK: Playhead timer (coarse; block mode updates once per second)

    private func startTimer() {
        timer?.invalidate()
        let interval: TimeInterval = playheadStyle == .block ? 0.25 : 0.1
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func restartTimerForStyle() { startTimer() }

    private func tick() {
        guard let engine else { return }
        isPlaying = engine.isPlaying
        let t = engine.musicalTime
        // Block mode: only publish on the second boundary so nothing re-draws in between.
        if playheadStyle == .block {
            if floor(t) != floor(playheadTime) || !isPlaying { playheadTime = t }
        } else {
            playheadTime = t
        }
        if isPlaying, followPlayhead, t > viewport.timeEnd || t < viewport.timeStart {
            ensureVisible(t)
        }
    }

    // MARK: Viewport (quantised)

    func stepScroll(_ direction: Double) {
        guard let piece else { return }
        let span = viewport.timeSpan
        var start = viewport.timeStart + direction * span * 0.85
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }

    func zoom(by factor: Double) {
        guard let piece else { return }
        let anchor = min(max(playheadTime, viewport.timeStart), viewport.timeEnd)
        var span = viewport.timeSpan / factor
        span = min(max(2, span), max(2, piece.duration))
        let frac = (anchor - viewport.timeStart) / max(viewport.timeSpan, 1e-9)
        var start = anchor - frac * span
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }

    private func ensureVisible(_ t: Double) {
        guard let piece else { return }
        let span = viewport.timeSpan
        // Jump so the playhead lands 15 % in from the left edge, like horizontalMoveGraph(0.85).
        var start = t - span * 0.15
        start = min(max(0, start), max(0, piece.duration - span))
        viewport.timeStart = start
        viewport.timeEnd = start + span
    }
}
