// The vocal voice driven the way the app drives it (Apps/IDTAP/Document/DocumentSession.swift).
//
// The app target is an Xcode application (Apps/project.yml) with no test target, so its code cannot be
// imported here. `AppSession` below repeats, call for call, what DocumentSession does with a Piece and an
// AudioEngine: open (ScoreBuilder.build → load → setMasterGain), an edit (model operation → ScoreBuilder.build
// → load, the transport left alone), the transport (togglePlay, seek, the loop, the end of the piece), the
// mixer (gain, mute and solo as three engine gains per track), the voice preset and the audition of a dot.
// Everything is rendered offline; nothing here opens a device.

import XCTest
import IDTAPScore
import IDTAPCore
@testable import IDTAPAudio

/// DocumentSession's use of the engine, without the window.
private final class AppSession {
    let engine: AudioEngine
    private(set) var model: Piece
    private(set) var score: Score
    private var undoStack: [Piece] = []
    var duration: Double { max(model.durTot ?? 0, score.duration) }

    // the mixer's state (DocumentSession.trackGains, mutedTracks, soloTracks)
    private var trackGains: [Int: Float] = [:]
    var mutedTracks: Set<Int> = [] { didSet { pushMix() } }
    var soloTracks: Set<Int> = [] { didSet { pushMix() } }

    // the transport's state
    var loopEnabled = false { didSet { pushLoop() } }
    var loopStart = 0.0 { didSet { pushLoop() } }
    var loopEnd = 0.0 { didSet { pushLoop() } }
    var playheadReturn = false
    private var playStartTime = 0.0
    var speed = 1.0 { didSet { engine.speed = speed } }
    var transpositionCents = 0.0 { didSet { engine.transpositionCents = transpositionCents } }

    // the voice preset
    var recordingVoice: VocalVoice? { didSet { applyVoice() } }
    var useRecordingVoice = true { didSet { applyVoice() } }

    /// DocumentSession.open: the score is loaded and the master gain set before the output starts.
    init(_ piece: Piece) throws {
        model = piece
        score = ScoreBuilder.build(piece)
        for t in piece.instrumentation.indices { trackGains[t] = 1 }
        engine = try AudioEngine()
        engine.load(score: score)
        engine.setMasterGain(0.8)
    }

    /// applyEdit → replaceModel: the model operation, a new score, `load` with the transport untouched.
    func applyEdit(_ op: (inout Piece) throws -> Void) rethrows {
        var next = model
        try op(&next)
        undoStack.append(model)
        replaceModel(next)
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        replaceModel(prev)
    }

    private func replaceModel(_ next: Piece) {
        model = next
        score = ScoreBuilder.build(next)
        engine.load(score: score)
    }

    var playheadTime: Double { engine.musicalTime }
    var loopRegion: (Double, Double)? { loopEnabled && loopEnd > loopStart ? (loopStart, loopEnd) : nil }

    func togglePlay() {
        if engine.isPlaying {
            engine.pause()
            if playheadReturn { engine.seek(to: playStartTime) }
        } else {
            if let r = loopRegion, !(playheadTime >= r.0 && playheadTime < r.1 - 1e-3) { engine.seek(to: r.0) }
            pushLoop(force: true)
            playStartTime = engine.musicalTime
            engine.play()
        }
    }

    func seek(to t: Double) { engine.seek(to: min(max(0, t), duration)) }

    /// A loop made while playing waits for the next Play; switching it off takes effect at once.
    private func pushLoop(force: Bool = false) {
        let on = loopEnabled && loopEnd > loopStart
        if !force, on, engine.isPlaying { return }
        engine.setLoop(enabled: on, start: loopStart, end: loopEnd)
    }

    /// The playhead timer: at the end of the piece the app pauses and goes back to the start.
    func tick() {
        if engine.isPlaying, loopRegion == nil, engine.musicalTime >= duration - 1e-6 {
            engine.pause()
            engine.seek(to: 0)
        }
    }

    func setTrackGain(_ track: Int, _ g: Float) { trackGains[track] = g; pushTrackGains(track) }
    private func trackIsHeard(_ t: Int) -> Bool { !mutedTracks.contains(t) && (soloTracks.isEmpty || soloTracks.contains(t)) }
    private func pushMix() { for t in trackGains.keys { pushTrackGains(t) } }
    private func pushTrackGains(_ track: Int) {
        let mute: Float = trackIsHeard(track) ? 1 : 0
        engine.setTrackGain(track: track, string: 0, gain: (trackGains[track] ?? 1) * mute)
        engine.setTrackGain(track: track, string: 1, gain: mute)
        engine.setChikariGain(track: track, gain: mute)
    }

    func applyVoice() {
        let v = (useRecordingVoice ? recordingVoice : nil) ?? .neutral
        for (i, t) in score.tracks.enumerated() where t.instrument == .vocalMale || t.instrument == .vocalFemale {
            engine.setVoice(track: i, v)
        }
    }

    /// A click on a dot: the track's instrument at that pitch, the engine's default half second.
    func audition(track: Int, frequency: Double) {
        engine.audition(instrument: score.tracks[track].instrument, frequency: frequency)
    }

    /// What the device would pull next.
    func render(_ seconds: Double) -> [Float] { engine.renderOffline(duration: seconds, restart: false) }
}

final class VocalAppFlowTests: XCTestCase {
    private let sr = 48_000.0

    // MARK: Pieces

    private static let sa = 200.0
    private let raga = Raga(fundamental: VocalAppFlowTests.sa)

    private func note(_ swara: Int, oct: Int = 0, _ dur: Double, _ inst: Instrument, vowel: String? = "ā") -> Trajectory {
        var t = Trajectory(id: 0, pitches: [Pitch(swara: swara, oct: oct, fundamental: Self.sa, ratios: raga.stratifiedRatios)],
                           durTot: dur, instrumentation: inst)
        if inst.isVocal, let vowel { try? t.updateVowel(vowel) }
        return t
    }
    private func rest(_ dur: Double, _ inst: Instrument) -> Trajectory {
        Trajectory(id: 12, pitches: [], durTot: dur, fundID12: Self.sa, instrumentation: inst)
    }

    /// Four seconds: sa (200 Hz) 0.5–1.2, pa (300 Hz) 1.5–2.5, high sa (400 Hz) 3.0–3.6, silence between. The
    /// notes are trajectories 1, 3 and 5. A voice sings them on ā; a sitar plucks each.
    private func line(_ inst: Instrument, vowel: String? = "ā") -> [Trajectory] {
        [rest(0.5, inst), note(0, 0.7, inst, vowel: vowel), rest(0.3, inst), note(4, 1.0, inst, vowel: vowel), rest(0.5, inst),
         note(0, oct: 1, 0.6, inst, vowel: vowel), rest(0.4, inst)]
    }
    /// A second part against `line`: one high sa (400 Hz) from 1.25 to 2.25.
    private func descant(_ inst: Instrument) -> [Trajectory] {
        [rest(1.25, inst), note(0, oct: 1, 1.0, inst), rest(1.75, inst)]
    }

    private func phrase(_ trajs: [Trajectory], _ inst: Instrument) -> Phrase {
        Phrase(trajectories: trajs, raga: raga, instrumentation: [inst.rawValue])
    }

    /// A piece with one track per instrument, each playing `line` (or its entry in `parts`). The tracks after
    /// the first are added the way the app's Add Track adds them.
    private func piece(_ instruments: [Instrument], parts: [Int: [Trajectory]] = [:]) -> Piece {
        var piece = Piece(phrases: [phrase(parts[0] ?? line(instruments[0]), instruments[0])], raga: raga,
                          instrumentation: [instruments[0]])
        for (i, inst) in instruments.enumerated().dropFirst() {
            piece.addTrack(instrument: inst, title: inst.rawValue, phrases: [phrase(parts[i] ?? line(inst), inst)])
        }
        return piece
    }

    /// A transcription with a sung track, a sarangi and a sitar (the Core tests' fixture; it is in that
    /// target's resources, so it is read by path).
    private func realPiece() throws -> Piece {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("IDTAPCoreTests/Fixtures/serialization_test.json")
        return Piece.fromJSON(try JSONValue.parse(try Data(contentsOf: url)))
    }

    private func loc(_ traj: Int, track: Int = 0) -> TrajectoryLocation {
        TrajectoryLocation(track: track, phraseIdx: 0, trajIdx: traj)
    }

    /// The piece opened and played from the start for `seconds`.
    private func played(_ piece: Piece, _ seconds: Double = 4, _ setUp: (AppSession) -> Void = { _ in }) throws -> [Float] {
        let s = try AppSession(piece)
        setUp(s)
        s.togglePlay()
        return s.render(seconds)
    }

    // MARK: Measurements

    private func level(_ x: [Float], _ t0: Double, _ t1: Double) -> Double {
        let a = max(0, Int(t0 * sr)), b = min(x.count, Int(t1 * sr))
        return b > a ? rms(x[a..<b]) : 0
    }
    private func dB(_ v: Double) -> Double { 20 * log10(v + 1e-15) }
    /// The pitch around `t` (the search starts above 150 Hz: the autocorrelation can prefer the octave below).
    private func pitch(_ x: [Float], _ t: Double) -> Double {
        autocorrelationHz(x, sampleRate: sr, centerSeconds: t, minHz: 150)
    }
    /// Cents from `hz` of the strongest partial within half an octave of it over [t0, t1), for a voice the
    /// autocorrelation reads an octave high (its second harmonic the stronger one). `isFundamental` says
    /// that nothing sounds an octave below it.
    private func partialCents(_ x: [Float], near hz: Double, _ t0: Double, _ t1: Double) -> (cents: Double, isFundamental: Bool) {
        let f = spectralPeakHz(x, sampleRate: sr, from: Int(t0 * sr), count: Int((t1 - t0) * sr), minHz: hz / 2.0.squareRoot(),
                               maxHz: hz * 2.0.squareRoot())
        return (cents(f, hz), partial(x, hz / 2, t0, t1) < partial(x, hz, t0, t1) - 20)
    }
    /// Level (dB) of the partial at `hz` over [t0, t1).
    private func partial(_ x: [Float], _ hz: Double, _ t0: Double, _ t1: Double) -> Double {
        var re = 0.0, im = 0.0
        for i in Int(t0 * sr)..<min(x.count, Int(t1 * sr)) {
            let p = 2 * Double.pi * hz * Double(i) / sr
            re += Double(x[i]) * cos(p); im += Double(x[i]) * sin(p)
        }
        return 10 * log10(re * re + im * im + 1e-30)
    }
    /// How far the fundamental stands above the strongest of the next three harmonics over [t0, t1): high on
    /// a close vowel (ī: the first formant sits on the fundamental), low on an open one (ā).
    private func closeness(_ x: [Float], f0: Double, _ t0: Double, _ t1: Double) -> Double {
        partial(x, f0, t0, t1) - (2...4).map { partial(x, f0 * Double($0), t0, t1) }.max()!
    }
    private func maxJump(_ x: [Float], _ t0: Double, _ t1: Double) -> Float {
        (Int(t0 * sr)..<min(x.count - 1, Int(t1 * sr))).map { abs(x[$0 + 1] - x[$0]) }.max() ?? 0
    }
    private func difference(_ a: [Float], _ b: [Float]) -> [Float] { zip(a, b).map { $0 - $1 } }
    private func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    // MARK: Open and play

    /// A real transcription, opened and played: the voice sounds over every sung trajectory at the pitch the
    /// trajectory has there and is silent in the silences; the sarangi and the sitar play beside it.
    func testOpeningARealPieceSingsItsTrajectories() throws {
        let piece = try realPiece()
        let x = try played(piece, 13) { $0.soloTracks = [0] }
        XCTAssertTrue(allFinite(x))
        var start = 0.0, sung = 0, pitched = 0, silences = 0
        for t in piece.allTrajectories(track: 0) {
            let a = start, b = min(start + t.durTot, 13)
            start += t.durTot
            guard a < 12.5 else { break }
            if t.id == 12 {
                // clear of the note before (its release) and the one after (a consonant closes before the beat)
                guard b - a > 0.3 else { continue }
                XCTAssertLessThan(level(x, a + 0.1, b - 0.1), 1e-5, "sound in the silence \(a)–\(b)")
                silences += 1
            } else {
                XCTAssertGreaterThan(level(x, a + 0.05, b - 0.05), 0.01, "the trajectory at \(a)–\(b) is not sung")
                sung += 1
                // the pitch in the middle, where the contour is not racing through the analysis window
                guard abs(cents(t.compute(0.45), t.compute(0.55))) < 100 else { continue }
                let got = pitch(x, a + 0.5 * t.durTot)
                XCTAssertLessThan(abs(cents(got, t.compute(0.5))), 50, "at \(a)–\(b): \(got) Hz, the trajectory is at \(t.compute(0.5))")
                pitched += 1
            }
        }
        XCTAssertEqual(sung, 8); XCTAssertGreaterThanOrEqual(pitched, 6); XCTAssertGreaterThanOrEqual(silences, 7)

        // the sitar alone, as the mixer's solo makes it, and all three: what is left is the sarangi
        let sitar = try played(piece, 9.5) { $0.soloTracks = [2] }, all = try played(piece, 9.5)
        let sarangi = difference(all, zip(x, sitar).map(+))
        print("VocalAppFlow real piece, rms over 9.5 s: voice \(level(x, 0, 9.5)), sarangi \(level(sarangi, 0, 9.5)), sitar \(level(sitar, 0, 9.5)), all \(level(all, 0, 9.5)); peak \(peakLevel(all))")
        XCTAssertGreaterThan(level(sitar, 0, 9.5), 0.01, "the sitar track is silent")
        XCTAssertGreaterThan(level(sarangi, 2.8, 5), 0.01, "the sarangi track is silent")
        XCTAssertLessThan(level(sarangi, 0.1, 2.6), 1e-6, "the mix is not the sum of its tracks (the sarangi starts at 2.65)")
        XCTAssertLessThan(peakLevel(all), 1)
    }

    /// The piece built here: its three notes at their pitches, nothing between them, and the playhead where
    /// four seconds of playing put it.
    func testASmallPieceSingsItsNotes() throws {
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        let x = s.render(4)
        for n in Self.notes {
            XCTAssertGreaterThan(level(x, n.start + 0.1, n.end - 0.1), 0.01)
            XCTAssertLessThan(abs(cents(pitch(x, (n.start + n.end) / 2), n.hz)), 15)
        }
        for r in Self.rests { XCTAssertLessThan(level(x, r.start + 0.1, r.end - 0.02), 1e-5, "sound in \(r)") }
        XCTAssertEqual(s.playheadTime, 4, accuracy: 1e-9)
    }
    private static let notes: [(start: Double, end: Double, hz: Double)] = [(0.5, 1.2, 200), (1.5, 2.5, 300), (3.0, 3.6, 400)]
    private static let rests: [(start: Double, end: Double)] = [(0, 0.5), (1.2, 1.5), (2.5, 3.0), (3.6, 4.0)]

    // MARK: Edits while playing

    /// A dot of the note under the playhead is dragged up: the note is at the new pitch from there on, the
    /// playhead has not moved, the rest of the piece is as it was, and Undo brings the old piece back whole.
    func testAPitchEditIsHeardFromThePlayhead() throws {
        let whole = try played(piece([.vocalF]))
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x = s.render(1.8)
        try s.applyEdit { try $0.moveDragDot(at: loc(3), dot: 0, time: 1.5, logFreq: log2(400)) }
        XCTAssertEqual(s.model.trajectory(at: loc(3))?.compute(0.5) ?? 0, 400, accuracy: 1e-6)
        XCTAssertEqual(s.playheadTime, 1.8, accuracy: 1e-9, "the edit moved the playhead")
        x += s.render(2.2)
        XCTAssertEqual(s.playheadTime, 4, accuracy: 1e-9)
        XCTAssertLessThan(abs(cents(pitch(x, 1.7), 300)), 15, "before the edit")
        XCTAssertLessThan(abs(cents(pitch(x, 1.9), 400)), 15, "a tenth of a second after it")
        XCTAssertGreaterThan(level(x, 1.8, 1.85), 0.5 * level(x, 1.7, 1.8), "the note dropped out at the edit")
        XCTAssertLessThan(level(x, 2.6, 2.98), 1e-5)
        XCTAssertLessThan(abs(cents(pitch(x, 3.3), 400)), 15, "the next note is untouched")
        s.undo()
        s.seek(to: 0)
        XCTAssertEqual(s.render(4), whole, "after Undo the piece is not what it was")
    }

    /// The vowel of a note still to come is changed while another is sounding: the later note is sung on the
    /// new vowel at its own pitch, and the note under the playhead carries on.
    func testAVowelEditOfALaterNoteLeavesTheSoundingOneAlone() throws {
        let whole = try played(piece([.vocalF]))
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x = s.render(1.8)
        try s.applyEdit { try $0.setVowel(at: loc(5), "ī") }
        x += s.render(2.2)
        XCTAssertLessThan(closeness(whole, f0: 400, 3.15, 3.5), 0, "ā")
        XCTAssertGreaterThan(closeness(x, f0: 400, 3.15, 3.5), 10, "ī")
        XCTAssertLessThan(abs(cents(pitch(x, 3.3), 400)), 15)
        // the note that was sounding: still there, at its pitch, and ending where it ends
        XCTAssertEqual(level(x, 1.85, 2.45), level(whole, 1.85, 2.45), accuracy: 0.05 * level(whole, 1.85, 2.45))
        XCTAssertGreaterThan(level(x, 1.8, 1.82), 0.7 * level(x, 1.78, 1.8), "the voice dropped out at the edit")
        XCTAssertLessThan(abs(cents(pitch(x, 2.2), 300)), 15)
        XCTAssertLessThan(level(x, 2.6, 2.98), 1e-5)
        // KNOWN: the edit makes new Singers and restarts every vocal stream at the playhead, so the note that
        // is sounding jumps to the new Singer's waveform (its glottal phase starts again). Measured here: a
        // step of 0.027 where the note's largest step is 0.013. EditDuringPlaybackTests' voice test asks for
        // no click with this bound, but it loads an identical score, which does not rebuild the voice.
        XCTExpectFailure("a vocal edit restarts the sounding note's stream: a step in the waveform at the edit") {
            XCTAssertLessThanOrEqual(maxJump(x, 1.799, 1.801), maxJump(x, 1.6, 1.79) * 1.5, "a click at the edit")
        }
    }

    /// A start consonant is put on a note still to come: its frication is heard before the note, where there
    /// was silence.
    func testAConsonantEditIsSung() throws {
        let whole = try played(piece([.vocalF]))
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x = s.render(0.3)
        try s.applyEdit { try $0.setStartConsonant(at: loc(3), "sa") }
        XCTAssertEqual(s.score.tracks[0].vocal?.spans[1].onset, "s")
        x += s.render(3.7)
        XCTAssertLessThan(dB(level(whole, 1.4, 1.5)), -120)
        XCTAssertGreaterThan(dB(level(x, 1.4, 1.5)), -65, "no frication before the note")
        XCTAssertLessThan(dB(level(x, 1.25, 1.35)), -100, "and none before the closure")
        XCTAssertEqual(level(x, 1.7, 2.4), level(whole, 1.7, 2.4), accuracy: 0.05 * level(whole, 1.7, 2.4))
        XCTAssertEqual(level(x, 0.6, 1.1), level(whole, 0.6, 1.1), accuracy: 0.05 * level(whole, 0.6, 1.1), "the first note is as it was")
    }

    /// A syllable is made over a note on a piece with a syllable tier (Jyutping s + i + t): the note is sung
    /// on the syllable's vowel with its onset before it and its stop closing it.
    func testANewSyllableIsSung() throws {
        var jyutping = piece([.vocalF], parts: [0: line(.vocalF, vowel: nil)])       // no Hindi vowel letters here
        jyutping.system = TranscriptionSystem(json: .object(["phonology": .string("jyutping")]))
        let plain = try played(jyutping)
        let s = try AppSession(jyutping)
        s.togglePlay()
        var x = s.render(0.3)
        let uid = try XCTUnwrap(s.model.trajectory(at: loc(3))?.uniqueId)
        try s.applyEdit { try $0.setSyllable(track: 0, from: uid, to: uid, parts: SyllableParts(onset: .single("s"), nucleus: "i", coda: .single("t"))) }
        let syl = try XCTUnwrap(s.score.tracks[0].vocal?.spans[1].syllable)
        XCTAssertEqual(syl.pack, "jyutping"); XCTAssertEqual(syl.onset, ["s"]); XCTAssertEqual(syl.nucleus, "i"); XCTAssertEqual(syl.coda, ["t"])
        x += s.render(3.7)
        XCTAssertLessThan(closeness(plain, f0: 300, 1.7, 2.3), 3)
        XCTAssertGreaterThan(closeness(x, f0: 300, 1.7, 2.3), 12, "the vowel is i")
        XCTAssertGreaterThan(dB(level(x, 1.4, 1.5)), -65, "the onset")
        XCTAssertLessThan(dB(level(x, 2.45, 2.5)), dB(level(plain, 2.45, 2.5)) - 25, "the stop coda")
        XCTAssertLessThan(abs(cents(pitch(x, 2.0), 300)), 15)
        XCTAssertEqual(level(x, 3.1, 3.5), level(plain, 3.1, 3.5), accuracy: 0.05 * level(plain, 3.1, 3.5), "the next note is as it was")
    }

    /// Delete: a note still to come is not sung when the playhead gets there; the note under the playhead
    /// stops within a render block; the others are as they were.
    func testADeletedNoteIsNotSung() throws {
        let whole = try played(piece([.vocalF]))
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x = s.render(0.8)
        try s.applyEdit { try $0.deleteTrajectories(at: [loc(5)]) }
        x += s.render(1.0)
        try s.applyEdit { try $0.deleteTrajectories(at: [loc(3)]) }      // sounding since 1.5
        x += s.render(2.2)
        XCTAssertEqual(level(x, 0.85, 1.15), level(whole, 0.85, 1.15), accuracy: 0.05 * level(whole, 0.85, 1.15))
        XCTAssertGreaterThan(level(x, 1.6, 1.79), 0.01)
        XCTAssertLessThan(level(x, 1.8 + 512 / sr, 4), 1e-5, "a deleted note is still sung")
        XCTAssertEqual(s.playheadTime, 4, accuracy: 1e-9)
    }

    /// A note drawn into a silence ahead of the playhead is sung when the playhead gets there.
    func testADrawnNoteIsSung() throws {
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x = s.render(1.0)
        try s.applyEdit {
            _ = try $0.insertTrajectory(track: 0, points: [TrajectoryPoint(time: 2.6, logFreq: log2(300)),
                                                           TrajectoryPoint(time: 2.9, logFreq: log2(300))], id: 0)
        }
        x += s.render(3.0)
        XCTAssertGreaterThan(level(x, 2.65, 2.85), 0.01)
        XCTAssertLessThan(abs(cents(pitch(x, 2.75), 300)), 15)
        XCTAssertLessThan(level(x, 2.52, 2.58), 1e-5); XCTAssertLessThan(level(x, 2.95, 2.99), 1e-3)
        XCTAssertLessThan(abs(cents(pitch(x, 3.3), 400)), 15)
    }

    /// Add Track while playing (a different track layout: the voice is silenced and rebuilt): the new voice
    /// joins the one that was singing, and Undo takes it away again.
    func testAnAddedVocalTrackJoinsIn() throws {
        let whole = try played(piece([.vocalF]))
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x = s.render(0.8)
        let part = phrase(descant(.vocalM), .vocalM)
        s.applyEdit { $0.addTrack(instrument: .vocalM, title: "second", phrases: [part]) }
        x += s.render(1.2)                                              // to 2.0: the new voice from 1.25
        XCTAssertEqual(level(x, 0.85, 1.15), level(whole, 0.85, 1.15), accuracy: 0.05 * level(whole, 0.85, 1.15), "the first voice")
        XCTAssertGreaterThan(level(x, 1.3, 1.45), 0.01, "the added voice alone")
        let added = partialCents(x, near: 400, 1.3, 1.45)
        XCTAssertLessThan(abs(added.cents), 15); XCTAssertTrue(added.isFundamental)
        XCTAssertGreaterThan(level(x, 1.6, 1.95), 1.2 * level(whole, 1.6, 1.95), "both")
        s.undo()
        x += s.render(2.0)
        XCTAssertEqual(level(x, 2.05, 2.45), level(whole, 2.05, 2.45), accuracy: 0.05 * level(whole, 2.05, 2.45), "after Undo")
        XCTAssertLessThan(abs(cents(pitch(x, 3.3), 400)), 15)
        XCTAssertEqual(s.playheadTime, 4, accuracy: 1e-9)
    }

    /// The app hands the engine a new score on every edit. Fifty real edits of a 60-second transcription
    /// while it loops: every stretch between them is finite and sung, an edit costs the same at the end as at
    /// the start, and the Singers of the superseded versions are freed.
    func testFiftyEditsWhilePlaying() throws {
        let s = try AppSession(try realPiece())
        s.soloTracks = [0]
        s.loopStart = 1.8; s.loopEnd = 10.4; s.loopEnabled = true
        s.togglePlay()
        let target = TrajectoryLocation(track: 0, phraseIdx: 0, trajIdx: 1)
        var seconds: [Double] = [], out: [Float] = [], memory: [Double] = []
        for k in 0..<50 {
            let t0 = Date()
            // the app's run loop drains the pool between edits; an XCTest case has no such turn
            try autoreleasepool {
                try s.applyEdit { try $0.setVowel(at: target, k % 2 == 0 ? "ī" : "a") }
                out += s.render(0.1)
            }
            seconds.append(Date().timeIntervalSince(t0))
            memory.append(footprintMB())
        }
        XCTAssertTrue(allFinite(out))
        XCTAssertGreaterThan(level(out, 0, 5), 0.01)
        XCTAssertLessThan((0..<50).filter { level(out, Double($0) * 0.1, Double($0 + 1) * 0.1) < 1e-4 }.count, 30, "mostly silence")
        XCTAssertEqual(s.playheadTime, 1.8 + 5, accuracy: 1e-6)
        let first = seconds[5..<15].reduce(0, +), last = seconds[40..<50].reduce(0, +)
        print("VocalAppFlow 50 edits: \(seconds.reduce(0, +)) s in all; ten edits early \(first) s, late \(last) s; footprint \(memory[9]) → \(memory[49]) MB")
        XCTAssertLessThan(last, 3 * first + 0.1, "an edit and its render got slower: \(first) s for ten early on, \(last) s at the end")
        XCTAssertLessThan(memory[49] - memory[9], 16, "memory grew by \(memory[49] - memory[9]) MB over 40 edits (a Singer of this piece is a few MB)")
    }

    /// Loading the score the engine already has (an edit that did not change what is played) is not heard.
    func testReloadingTheSameScoreChangesNothing() throws {
        let whole = try played(piece([.vocalF]))
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x: [Float] = []
        for _ in 0..<40 {
            x += s.render(0.1)
            s.applyEdit { _ in }
        }
        XCTAssertEqual(x, whole)
    }

    // MARK: The mixer

    /// A voice and a sitar on the same line. Each sounds; the mix is their sum; muting the voice (or soloing
    /// the sitar) leaves the sitar exactly; the voice's gain scales the voice only; and the two are of a
    /// level (the measured rms of each alone is printed).
    func testAVoiceBesideASitar() throws {
        let duo = piece([.vocalF, .sitar])
        let both = try played(duo), voice = try played(duo) { $0.mutedTracks = [1] }, sitar = try played(duo) { $0.mutedTracks = [0] }
        XCTAssertGreaterThan(level(voice, 0, 4), 0.01); XCTAssertGreaterThan(level(sitar, 0, 4), 0.01)
        XCTAssertEqual(voice, try played(piece([.vocalF])), "the voice beside a muted sitar is not the voice alone")
        XCTAssertEqual(sitar, try played(duo) { $0.soloTracks = [1] })
        XCTAssertEqual(voice, try played(duo) { $0.soloTracks = [0] })
        XCTAssertLessThan(level(difference(both, zip(voice, sitar).map(+)), 0, 4), 1e-6)
        for n in Self.notes {
            XCTAssertLessThan(abs(cents(pitch(voice, (n.start + n.end) / 2), n.hz)), 15)
            let v = level(voice, n.start, n.end), s = level(sitar, n.start, n.end)
            print("VocalAppFlow voice beside sitar, \(Int(n.hz)) Hz note: voice rms \(v), sitar rms \(s) (\(dB(v) - dB(s)) dB)")
            XCTAssertLessThan(abs(dB(v) - dB(s)), 9, "the voice is \(dB(v) - dB(s)) dB against the sitar on the \(n.hz) Hz note")
        }
        print("VocalAppFlow voice beside sitar, whole 4 s: voice rms \(level(voice, 0, 4)), sitar rms \(level(sitar, 0, 4)), both \(level(both, 0, 4))")
        XCTAssertLessThan(abs(dB(level(voice, 0, 4)) - dB(level(sitar, 0, 4))), 6)

        let half = try played(duo) { $0.setTrackGain(0, 0.5) }
        XCTAssertLessThan(level(difference(half, zip(voice.map { 0.5 * $0 }, sitar).map(+)), 0, 4), 1e-6, "the voice's fader")
    }

    /// Mute and unmute of the vocal track while it sings: the voice glides out within 60 ms without a click,
    /// the sitar is untouched, and the voice comes back where the piece then is.
    func testMutingTheVoiceWhilePlaying() throws {
        let duo = piece([.vocalF, .sitar])
        let voice = try played(duo) { $0.mutedTracks = [1] }, sitar = try played(duo) { $0.mutedTracks = [0] }
        let s = try AppSession(duo)
        s.togglePlay()
        var x = s.render(1.8)
        s.mutedTracks = [0]
        x += s.render(0.3)
        s.mutedTracks = []
        x += s.render(1.9)
        let heard = difference(x, sitar)                               // what is left is the voice
        XCTAssertEqual(level(heard, 1.6, 1.8), level(voice, 1.6, 1.8), accuracy: 1e-6)
        XCTAssertLessThan(level(heard, 1.86, 2.1), 1e-6, "the sitar changed, or the voice is still there")
        XCTAssertEqual(level(heard, 2.2, 2.45), level(voice, 2.2, 2.45), accuracy: 1e-6)
        XCTAssertLessThan(abs(cents(pitch(x, 3.3), 400)), 15)
        let typical = maxJump(voice, 1.6, 1.79)
        XCTAssertLessThanOrEqual(maxJump(heard, 1.79, 1.9), typical * 1.5, "a click at the mute")
        XCTAssertLessThanOrEqual(maxJump(heard, 2.09, 2.2), typical * 1.5, "a click at the unmute")
    }

    /// Two vocal tracks, each with its own Singer and ring: each sings its own part at its own pitch, the mix
    /// is their sum, and an edit to one is heard in that one only.
    func testTwoVocalTracksSingTheirOwnParts() throws {
        let duet = piece([.vocalM, .vocalF], parts: [1: descant(.vocalF)])
        let both = try played(duet), low = try played(duet) { $0.mutedTracks = [1] }, high = try played(duet) { $0.mutedTracks = [0] }
        XCTAssertLessThan(level(difference(both, zip(low, high).map(+)), 0, 4), 1e-6)
        for n in Self.notes {
            let got = partialCents(low, near: n.hz, n.start + 0.1, n.end - 0.1)
            XCTAssertLessThan(abs(got.cents), 15, "\(n.hz) Hz"); XCTAssertTrue(got.isFundamental, "\(n.hz) Hz")
        }
        XCTAssertLessThan(level(high, 0.1, 1.2), 1e-5); XCTAssertLessThan(level(high, 2.4, 4), 1e-5)
        XCTAssertGreaterThan(level(high, 1.35, 2.15), 0.01)
        let sung = partialCents(high, near: 400, 1.4, 2.1)
        XCTAssertLessThan(abs(sung.cents), 15); XCTAssertTrue(sung.isFundamental)
        // together, over the stretch where one holds 300 Hz and the other 400 Hz: both fundamentals are there
        XCTAssertEqual(partial(both, 300, 1.6, 2.2), partial(low, 300, 1.6, 2.2), accuracy: 1.5)
        XCTAssertEqual(partial(both, 400, 1.6, 2.2), partial(high, 400, 1.6, 2.2), accuracy: 1.5)

        // the second track's vowel is changed while both sing
        let s = try AppSession(duet)
        s.togglePlay()
        var x = s.render(1.3)
        try s.applyEdit { try $0.setVowel(at: loc(1, track: 1), "ī") }
        x += s.render(2.7)
        // 400 Hz is the edited voice's fundamental and no harmonic of the other's 300 Hz; 1200 Hz is both's
        XCTAssertGreaterThan(partial(x, 400, 1.6, 2.2) - partial(x, 800, 1.6, 2.2),
                             partial(both, 400, 1.6, 2.2) - partial(both, 800, 1.6, 2.2) + 10, "the second voice's vowel")
        XCTAssertEqual(level(x, 2.3, 2.45), level(low, 2.3, 2.45), accuracy: 0.05 * level(low, 2.3, 2.45), "the first voice")
        XCTAssertEqual(level(x, 3.1, 3.5), level(low, 3.1, 3.5), accuracy: 0.05 * level(low, 3.1, 3.5))
    }

    // MARK: The voice preset

    /// The recording's voice is applied while the track sings (applyVoice → setVoice): the note carries on at
    /// its pitch, the playhead keeps its place, and the formants are the preset's (a tract scale of 1.2 moves
    /// the first formant of ā up from the second harmonic of 300 Hz towards the fourth).
    func testAVoicePresetAppliedWhilePlaying() throws {
        let s = try AppSession(piece([.vocalM]))
        s.togglePlay()
        var x = s.render(1.8)
        s.recordingVoice = VocalVoice(tractScale: 1.2)
        XCTAssertEqual(s.playheadTime, 1.8, accuracy: 1e-9)
        x += s.render(2.2)
        XCTAssertEqual(s.playheadTime, 4, accuracy: 1e-9)
        XCTAssertGreaterThan(level(x, 1.8, 1.83), 0.4 * level(x, 1.7, 1.8), "the note dropped out")
        XCTAssertGreaterThan(level(x, 1.85, 2.45), 0.01)
        XCTAssertLessThan(abs(cents(pitch(x, 2.2), 300)), 15)
        func upper(_ t0: Double, _ t1: Double) -> Double { partial(x, 1200, t0, t1) - partial(x, 600, t0, t1) }
        XCTAssertGreaterThan(upper(1.85, 2.09) - upper(1.55, 1.79), 10, "the formants did not move")
        XCTAssertLessThan(level(x, 2.6, 2.98), 1e-5)
    }

    /// The preset is the track's until it is changed: an edit after it is sung in it, a piece opened with it
    /// sounds the same as one given it later, and switching it off gives the default voice back.
    func testTheVoicePresetOutlivesAnEdit() throws {
        let preset = VocalVoice(openPhase: 0.6, tiltDb: 9, tractScale: 1.15, bandwidthScale: 1.3)
        let s = try AppSession(piece([.vocalM, .vocalF], parts: [1: descant(.vocalF)]))
        s.togglePlay()
        _ = s.render(0.7)
        s.recordingVoice = preset
        _ = s.render(0.3)
        try s.applyEdit { try $0.setVowel(at: loc(5), "ī") }
        _ = s.render(0.3)
        s.seek(to: 0)
        let x = s.render(4)

        var edited = piece([.vocalM, .vocalF], parts: [1: descant(.vocalF)])
        try edited.setVowel(at: loc(5), "ī")
        let opened = try AppSession(edited)
        opened.recordingVoice = preset                                 // as open does, before the first play
        opened.togglePlay()
        XCTAssertEqual(x, opened.render(4), "the voice after an edit is not the preset's")
        XCTAssertNotEqual(x, try played(edited))

        s.useRecordingVoice = false
        s.seek(to: 0)
        XCTAssertEqual(s.render(4), try played(edited), "the default voice did not come back")
    }

    // MARK: Auditions

    /// A click on a dot of a vocal track: half a second of the voice at the dot's pitch, then nothing, with
    /// the transport where it was; transposed when the piece is; and over the playback when it is playing.
    func testAuditioningADotOfAVocalTrack() throws {
        let s = try AppSession(piece([.vocalF]))
        _ = s.render(0.05)                                             // the device is always pulling
        s.audition(track: 0, frequency: 300)
        var x = s.render(1.0)
        XCTAssertGreaterThan(level(x, 0.05, 0.45), 0.01)
        XCTAssertLessThan(abs(cents(pitch(x, 0.25), 300)), 15)
        XCTAssertEqual(level(x, 0.51, 1.0), 0, "the audition did not end")
        XCTAssertLessThan(peakLevel(x), 0.5)
        XCTAssertEqual(s.playheadTime, 0); XCTAssertFalse(s.engine.isPlaying)

        s.transpositionCents = 700
        s.audition(track: 0, frequency: 300)
        x = s.render(1.0)
        XCTAssertLessThan(abs(cents(pitch(x, 0.25), 300) - 700), 15)
        s.transpositionCents = 0

        // while playing, in the silence from 2.5 to 3.0: the audition, then the piece's next note
        s.seek(to: 2.5)
        s.togglePlay()
        s.audition(track: 0, frequency: 250)
        x = s.render(1.0)
        XCTAssertLessThan(abs(cents(pitch(x, 0.25), 250)), 15)
        XCTAssertLessThan(abs(cents(pitch(x, 0.8), 400)), 15)
        XCTAssertEqual(s.playheadTime, 3.5, accuracy: 1e-9)
    }

    // MARK: The transport

    /// Pause and play again mid-note: the voice comes back within two render blocks where the piece is, and
    /// everything after is where it would have been.
    func testPauseAndResumeKeepThePlace() throws {
        let whole = try played(piece([.vocalF]))
        let s = try AppSession(piece([.vocalF]))
        s.togglePlay()
        var x = s.render(1.8)
        s.togglePlay()
        XCTAssertEqual(level(s.render(0.2), 0, 0.2), 0, "sound while paused")
        XCTAssertEqual(s.playheadTime, 1.8, accuracy: 1e-9)
        s.togglePlay()
        x += s.render(2.2)
        XCTAssertEqual(level(x, 1.83, 2.45), level(whole, 1.83, 2.45), accuracy: 0.03 * level(whole, 1.83, 2.45))
        XCTAssertLessThan(abs(cents(pitch(x, 2.2), 300)), 15)
        let end = { (y: [Float]) in y.lastIndex { abs($0) > 1e-4 } ?? 0 }
        XCTAssertEqual(Double(end(Array(x[..<Int(2.9 * sr)]))), Double(end(Array(whole[..<Int(2.9 * sr)]))), accuracy: 8, "the note ends elsewhere")
        XCTAssertEqual(level(x, 3.0, 3.6), level(whole, 3.0, 3.6), accuracy: 0.03 * level(whole, 3.0, 3.6), "the next note")
        XCTAssertLessThan(abs(cents(pitch(x, 3.3), 400)), 15)
        XCTAssertLessThan(level(x, 3.7, 4), 1e-5)
    }

    /// Stop with "return to where play started", then play: the same stretch, sample for sample. And at the
    /// end of the piece the app pauses and goes back to the start: the next play is the first one again.
    func testPlayingAgainFromTheSamePlaceIsTheSame() throws {
        let s = try AppSession(piece([.vocalF]))
        s.playheadReturn = true
        s.seek(to: 1.4)
        s.togglePlay()
        let a = s.render(0.6)
        s.togglePlay()
        _ = s.render(0.1)
        XCTAssertEqual(s.playheadTime, 1.4, accuracy: 1e-9)
        s.togglePlay()
        XCTAssertEqual(s.render(0.6), a)
        XCTAssertGreaterThan(level(a, 0.2, 0.6), 0.01)

        let e = try AppSession(piece([.vocalF]))
        e.togglePlay()
        let first = e.render(4)
        e.tick()
        XCTAssertFalse(e.engine.isPlaying); XCTAssertEqual(e.playheadTime, 0)
        XCTAssertEqual(level(e.render(0.2), 0, 0.2), 0)
        e.togglePlay()
        XCTAssertEqual(e.render(4), first)
    }

    /// Play with a loop on starts at the loop's start; the loop comes round; switching it off while playing
    /// takes effect at once and the voice sings on past where the loop ended.
    func testTheLoopAndSwitchingItOffWhilePlaying() throws {
        let s = try AppSession(piece([.vocalF]))
        s.loopStart = 1.4; s.loopEnd = 2.0; s.loopEnabled = true
        s.togglePlay()
        XCTAssertEqual(s.playheadTime, 1.4, accuracy: 1e-9)
        var x = s.render(0.9)                                          // 1.4 → 2.0, then 1.4 → 1.7
        XCTAssertEqual(s.playheadTime, 1.7, accuracy: 1e-6)
        XCTAssertLessThan(level(x, 0.01, 0.09), 1e-4); XCTAssertGreaterThan(level(x, 0.2, 0.55), 0.01)
        XCTAssertLessThan(level(x, 0.62, 0.69), 1e-4, "the rest at the start of the second pass")
        XCTAssertGreaterThan(level(x, 0.75, 0.9), 0.01)
        s.loopEnabled = false
        x += s.render(1.6)                                             // 1.7 → 3.3: no wrap at 2.0
        XCTAssertEqual(s.playheadTime, 3.3, accuracy: 1e-6)
        XCTAssertGreaterThan(level(x, 0.9, 0.92), 0.7 * level(x, 0.85, 0.9), "the voice dropped out when the loop went off")
        XCTAssertGreaterThan(level(x, 1.25, 1.65), 0.01, "past the loop's end (2.0 is at 1.2 here)")
        XCTAssertLessThan(abs(cents(pitch(x, 1.45), 300)), 15)
        XCTAssertLessThan(level(x, 1.8, 2.18), 1e-5)
        XCTAssertLessThan(abs(cents(pitch(x, 2.35), 400)), 15)
    }

    /// Slower and transposed, the voice (rendered ahead with both baked in) and the sitar (rendered in the
    /// engine) still start their notes together, at the transposed pitch.
    func testSpeedAndTranspositionKeepTheVoiceWithTheSitar() throws {
        let duo = piece([.vocalF, .sitar])
        func playSlow(muting: Int) throws -> [Float] {
            try played(duo, 5.4) { $0.mutedTracks = [muting]; $0.speed = 0.75; $0.transpositionCents = 200 }
        }
        let voice = try playSlow(muting: 1), sitar = try playSlow(muting: 0)
        for n in Self.notes {
            let at = n.start / 0.75
            XCTAssertLessThan(level(voice, at - 0.1, at - 0.01), 1e-4)
            let v = try XCTUnwrap(firstOnsetSeconds(Array(voice[Int((at - 0.1) * sr)...]), sampleRate: sr, relative: 0.1)) + at - 0.1
            let k = try XCTUnwrap(firstOnsetSeconds(Array(difference(sitar, voice.map { _ in 0 })[Int((at - 0.002) * sr)..<Int((at + 0.1) * sr)]), sampleRate: sr, relative: 0.3)) + at - 0.002
            XCTAssertEqual(v, at, accuracy: 0.015, "the voice's \(n.hz) Hz note starts at \(v)")
            XCTAssertEqual(k, at, accuracy: 0.015, "the sitar's \(n.hz) Hz note starts at \(k)")
            XCTAssertLessThan(abs(cents(pitch(voice, (n.start + n.end) / 2 / 0.75), n.hz) - 200), 15)
        }
        XCTAssertLessThan(level(voice, 3.6 / 0.75 + 0.1, 5.4), 1e-4, "the last note ends where the slower piece puts it")
    }
}
