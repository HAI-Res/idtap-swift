// DisplayDescription — what the timeline should draw for a Piece, as plain data.
//
// IDTAPCanvas owns `DisplayPiece` and must not import Core; Core must not import Canvas. So the
// builder lives here and produces Core-local structs with the SAME SHAPE as Canvas's
// `DisplayPiece` / `DisplayTrajectory` / `SargamLine` / `DisplayMarker` (the polyline is named
// `Polyline` here only because `Trajectory` is the model type). The integrator adapts one line
// per field. Sampling follows TranscriptionLayer.vue `makeTrajData`: one point every
// `minDrawDur` (10 ms), `linSpace`d across the trajectory, y = `compute(x, logScale: true)`.

import Foundation

public struct DisplayDescription: Equatable, Sendable {

    public struct Point: Equatable, Sendable {
        public var t: Double
        public var lf: Double
        public init(t: Double, lf: Double) { self.t = t; self.lf = lf }
    }

    public struct Polyline: Equatable, Sendable {
        public var id: String
        public var track: Int
        public var string: Int
        public var points: [Point]
        public var trajectoryID: Int32
        public var isSilent: Bool
        /// The phrase the trajectory belongs to (for incremental updates); -1 when unknown.
        public var phraseIdx: Int
        public init(id: String, track: Int, string: Int, points: [Point], trajectoryID: Int32, isSilent: Bool,
                    phraseIdx: Int = -1) {
            self.id = id; self.track = track; self.string = string; self.points = points
            self.trajectoryID = trajectoryID; self.isSilent = isSilent; self.phraseIdx = phraseIdx
        }
    }

    public struct SargamLine: Equatable, Sendable {
        public var logFreq: Double
        public var label: String
        /// 0 = sa, 1 = pa, 2 = other.
        public var rank: Int
        /// The raga pitch, so the label can be named in another scale system.
        public var pitch: Pitch?
        public init(logFreq: Double, label: String, rank: Int, pitch: Pitch? = nil) {
            self.logFreq = logFreq; self.label = label; self.rank = rank; self.pitch = pitch
        }
    }

    public struct Marker: Equatable, Sendable {
        public enum Kind: Sendable, Equatable {
            case pluck, dampen, hammerOn, hammerOff, slide, krintin, chikari, phraseDivision,
                 sectionStart, meterPulse, sargamLabel, vowel, consonant, bol, syllable
        }
        public var kind: Kind
        public var time: Double
        /// nil = spans the full height (phrase divisions, meter pulses).
        public var logFreq: Double?
        public var text: String?
        /// A syllable's romanization, when it has one beside its orthography (shown by "Syllables in Latin Letters").
        public var romanization: String?
        /// Meter layer for pulses; track index for everything else.
        public var layer: Int
        /// The string a glyph sits on (second-string glyphs are drawn darker, as the web does).
        public var string: Int = 0
        /// Sargam labels only: where the web puts the text relative to the curve
        /// (TranscriptionLayer.vue `renderSargam` positions 0…5: 0 below, 1 above, 2 above-left,
        /// 3 below-left, 4 above-right, 5 below-right). nil for every other kind.
        public var position: Int?
        /// The uniqueId of the trajectory a glyph belongs to (pluck, dampen, hammer/slide,
        /// krintin, sargam label, bol, vowel, consonant); nil for structural markers.
        public var trajectoryID: String?
        /// The phrase a per-phrase marker belongs to (divisions, section starts, glyphs, vowels,
        /// consonants); nil for track-level labels (sargam, bol, chikari) and meter pulses.
        public var phraseIdx: Int?
        /// Sargam labels only: the pitch named, so it can be named in another scale system.
        public var pitch: Pitch?
        public init(kind: Kind, time: Double, logFreq: Double? = nil, text: String? = nil, layer: Int = 0,
                    position: Int? = nil, trajectoryID: String? = nil, phraseIdx: Int? = nil) {
            self.kind = kind; self.time = time; self.logFreq = logFreq; self.text = text; self.layer = layer
            self.position = position
            self.trajectoryID = trajectoryID
            self.phraseIdx = phraseIdx
        }
    }

    public var duration: Double
    public var trajectories: [Polyline]
    public var sargamLines: [SargamLine]
    public var markers: [Marker]
    /// Per track, the phrase start times the description was built from (for `update`).
    public var phraseStarts: [[Double]]

    public init(duration: Double,
                trajectories: [Polyline] = [],
                sargamLines: [SargamLine] = [],
                markers: [Marker] = [],
                phraseStarts: [[Double]] = []) {
        self.duration = duration
        self.trajectories = trajectories
        self.sargamLines = sargamLines
        self.markers = markers
        self.phraseStarts = phraseStarts
    }

    // MARK: - Builder

    /// The web's `minDrawDur` (EditorComponent.vue:683).
    public static let defaultMinDrawDur = 0.01

    /// The spectrogram's frequency range, which is also the sargam-line range.
    public static let lineRange = (low: 75.0, high: 2400.0)

    public static func build(_ piece: Piece, minDrawDur: Double = defaultMinDrawDur) -> DisplayDescription {
        var d = DisplayDescription(duration: piece.durTot ?? 0, sargamLines: sargamLines(piece.raga))
        for t in piece.phraseGrid.indices {
            let phrases = Set(piece.phraseGrid[t].indices)
            let items = phraseItems(piece, track: t, phrases: phrases, minDrawDur: minDrawDur)
            d.trajectories.append(contentsOf: items.polylines)
            d.markers.append(contentsOf: items.markers)
            d.markers.append(contentsOf: trackLabels(piece, track: t))
        }
        d.markers.append(contentsOf: meterMarkers(piece))
        d.markers.sort { $0.time < $1.time }
        d.phraseStarts = piece.phraseGrid.map { $0.map { $0.startTime ?? 0 } }
        return d
    }

    /// Rebuilds only what an edit could have touched: the named phrases of `track`, every phrase
    /// of that track whose start time moved since `previous` was built or whose trajectories or
    /// section flag differ from what was drawn for it (a nudged division moves a trajectory into
    /// a neighbour whose start does not move), the track's label pass (sargam labels, bols,
    /// chikaris — cheap, no sampling) and the meter pulses. Falls back to rebuilding the whole
    /// track when its phrase count changed (indices would have shifted). Items drawn for phrases
    /// that no longer exist are dropped. `changedPhrases` is still needed for edits that change a
    /// trajectory in place (drag dot, retype, vowel…); structure is detected here.
    public static func update(_ previous: DisplayDescription, for piece: Piece, track t: Int,
                              changedPhrases: Set<Int>, minDrawDur: Double = defaultMinDrawDur) -> DisplayDescription {
        guard piece.phraseGrid.indices.contains(t) else { return build(piece, minDrawDur: minDrawDur) }
        let phrases = piece.phraseGrid[t]
        let starts = phrases.map { $0.startTime ?? 0 }
        let old = previous.phraseStarts.indices.contains(t) ? previous.phraseStarts[t] : []
        var affected = changedPhrases.filter { phrases.indices.contains($0) }
        if old.count != starts.count || previous.phraseStarts.count != piece.phraseGrid.count {
            affected = Set(phrases.indices)
        } else {
            for (p, st) in starts.enumerated() where abs(st - old[p]) > 1e-9 { affected.insert(p) }
            var drawnIds: [Int: Set<String>] = [:]
            for pl in previous.trajectories where pl.track == t { drawnIds[pl.phraseIdx, default: []].insert(pl.id) }
            let drawnSections = Set(previous.markers.filter { $0.layer == t && $0.kind == .sectionStart }.compactMap(\.phraseIdx))
            let strings = stringCount(piece, track: t)
            for (p, phrase) in phrases.enumerated() where !affected.contains(p) {
                let ids = Set(phrase.trajectoryGrid.prefix(strings).flatMap { $0.map(\.uniqueId) })
                if ids != drawnIds[p] ?? [] || (phrase.isSectionStart == true) != drawnSections.contains(p) {
                    affected.insert(p)
                }
            }
        }
        var d = previous
        d.duration = piece.durTot ?? 0
        d.sargamLines = sargamLines(piece.raga)
        func stale(_ phraseIdx: Int) -> Bool { !phrases.indices.contains(phraseIdx) || affected.contains(phraseIdx) }
        d.trajectories.removeAll { $0.track == t && stale($0.phraseIdx) }
        d.markers.removeAll { m in
            m.kind == .meterPulse || (m.layer == t && (m.phraseIdx == nil || stale(m.phraseIdx!)))
        }
        let items = phraseItems(piece, track: t, phrases: affected, minDrawDur: minDrawDur)
        d.trajectories.append(contentsOf: items.polylines)
        d.trajectories.sort { ($0.track, $0.string, $0.phraseIdx, $0.points.first?.t ?? 0) < ($1.track, $1.string, $1.phraseIdx, $1.points.first?.t ?? 0) }
        d.markers.append(contentsOf: items.markers)
        d.markers.append(contentsOf: trackLabels(piece, track: t))
        d.markers.append(contentsOf: meterMarkers(piece))
        d.markers.sort { $0.time < $1.time }
        d.phraseStarts = piece.phraseGrid.map { $0.map { $0.startTime ?? 0 } }
        return d
    }

    /// Whole-track granularity of `update`.
    public static func update(_ previous: DisplayDescription, for piece: Piece, changedTracks: Set<Int>,
                              minDrawDur: Double = defaultMinDrawDur) -> DisplayDescription {
        var d = previous
        for t in changedTracks.sorted() where piece.phraseGrid.indices.contains(t) {
            d = update(d, for: piece, track: t, changedPhrases: Set(piece.phraseGrid[t].indices), minDrawDur: minDrawDur)
        }
        return d
    }

    /// How many strings of a track are drawn (both for a polyphonic instrument).
    static func stringCount(_ piece: Piece, track t: Int) -> Int {
        let instrument = piece.instrumentation.indices.contains(t) ? piece.instrumentation[t] : .sitar
        return instrument.isPolyphonic ? 2 : 1
    }

    /// Polylines and per-phrase markers for the given phrases of a track.
    static func phraseItems(_ piece: Piece, track t: Int, phrases: Set<Int>,
                            minDrawDur: Double) -> (polylines: [Polyline], markers: [Marker]) {
        var polylines: [Polyline] = []
        var markers: [Marker] = []
        let instrument = piece.instrumentation.indices.contains(t) ? piece.instrumentation[t] : .sitar
        let stringCount = stringCount(piece, track: t)
        for p in phrases.sorted() {
            let phrase = piece.phraseGrid[t][p]
            let phraseStart = phrase.startTime ?? 0
            markers.append(Marker(kind: .phraseDivision, time: phraseStart, layer: t, phraseIdx: p))
            if phrase.isSectionStart == true {
                markers.append(Marker(kind: .sectionStart, time: phraseStart, layer: t, phraseIdx: p))
            }
            // One text display: a phrase with a syllable tier shows its syllables, and the older
            // per-trajectory vowel labels and consonant marks (which the tier projects into, so they
            // repeated it) are left out. A phrase without a tier still shows the older ones.
            let hasTier = !(phrase.syllables ?? []).isEmpty
            for s in 0..<Swift.min(stringCount, phrase.trajectoryGrid.count) {
                var cursor = 0.0
                for traj in phrase.trajectoryGrid[s] {
                    let start = phraseStart + (s == 0 ? cursor : (traj.startTime ?? cursor))
                    cursor += traj.durTot
                    if traj.id == 12 {
                        polylines.append(Polyline(id: traj.uniqueId, track: t, string: s, points: [],
                                                  trajectoryID: 12, isSilent: true, phraseIdx: p))
                        continue
                    }
                    polylines.append(Polyline(id: traj.uniqueId, track: t, string: s,
                                              points: sample(traj, start: start, minDrawDur: minDrawDur),
                                              trajectoryID: Int32(traj.id), isSilent: false, phraseIdx: p))
                    var glyphs: [Marker] = []
                    if instrument == .sitar {
                        glyphs = sitarGlyphs(traj, start: start, track: t)
                    } else if instrument.isVocal, !hasTier {
                        glyphs = consonantSymbols(traj, start: start, track: t)
                    }
                    for i in glyphs.indices { glyphs[i].phraseIdx = p; glyphs[i].string = s }
                    markers.append(contentsOf: glyphs)
                }
            }
            if instrument.isVocal {
                for s in 0..<Swift.min(stringCount, phrase.trajectoryGrid.count) where !hasTier {
                    var vs = vowelLabels(phrase, phraseIdx: p, track: t, stringIdx: s)
                    for i in vs.indices { vs[i].phraseIdx = p }
                    markers.append(contentsOf: vs)
                }
                markers.append(contentsOf: syllableMarkers(phrase, phraseIdx: p, track: t))
            }
        }
        return (polylines, markers)
    }

    /// The track-level label pass: sargam labels and bols on the main string, chikaris.
    static func trackLabels(_ piece: Piece, track t: Int) -> [Marker] {
        let trajs = piece.allTrajectories(track: t, stringIdx: 0)
        let starts = trajectoryStarts(piece, track: t, stringIdx: 0)
        var out = sargamLabels(trajs, starts: starts, track: t,
                               phraseEnds: piece.phraseGrid[t].map { ($0.startTime ?? 0) + ($0.durTot ?? 0) })
        out.append(contentsOf: bols(trajs, starts: starts, track: t))
        out.append(contentsOf: chikariMarkers(piece, track: t))
        return out
    }

    static func meterMarkers(_ piece: Piece) -> [Marker] {
        piece.meters.flatMap { m in
            m.allPulses.map { Marker(kind: .meterPulse, time: $0.realTime, layer: $0.lowestLayer ?? 0) }
        }
    }

    /// piece.ts `trajStartTimes`: the main string is cumulative `durTot` from 0; a second string
    /// is timed from its phrase (`phrase.startTime + traj.startTime`) because its trajectories
    /// do not line up with the main string's.
    public static func trajectoryStarts(_ piece: Piece, track t: Int, stringIdx s: Int) -> [Double] {
        guard piece.phraseGrid.indices.contains(t) else { return [] }
        if s == 0 {
            var out: [Double] = []
            var cursor = 0.0
            for traj in piece.allTrajectories(track: t, stringIdx: 0) {
                out.append(cursor)
                cursor += traj.durTot
            }
            return out
        }
        var out: [Double] = []
        for phrase in piece.phraseGrid[t] where phrase.trajectoryGrid.indices.contains(s) {
            let phraseStart = phrase.startTime ?? 0
            var cursor = 0.0
            for traj in phrase.trajectoryGrid[s] {
                out.append(phraseStart + (traj.startTime ?? cursor))
                cursor += traj.durTot
            }
        }
        return out
    }

    /// `makeTrajData`: `round(durTot / minDrawDur)` points, never fewer than two so a very short
    /// trajectory still draws as a segment.
    public static func sample(_ traj: Trajectory, start: Double,
                              minDrawDur: Double = defaultMinDrawDur) -> [Point] {
        let end = start + traj.durTot
        let count = Swift.max(2, Int((traj.durTot / minDrawDur).rounded()))
        let times = linSpace(start, end, count)
        return times.map { time in
            let x = traj.durTot > 0 ? (time - start) / traj.durTot : 0
            return Point(t: time, lf: traj.compute(x, logScale: true))
        }
    }

    // MARK: Sitar glyphs (renderPlucks, renderDampener, renderKrintin)

    static func sitarGlyphs(_ traj: Trajectory, start: Double, track: Int) -> [Marker] {
        var out: [Marker] = []
        for (key, art) in traj.articulations.sorted(by: { $0.key < $1.key }) {
            guard let frac = jsNumber(key) ?? Double(key) else { continue }
            let x = Swift.min(Swift.max(frac, 0), 1)
            switch art.name {
            case "pluck":
                // renderPlucks draws at the pitch at the key; keys are "0.00" in practice.
                out.append(Marker(kind: .pluck, time: start + frac * traj.durTot,
                                  logFreq: traj.compute(x, logScale: true), text: art.stroke, layer: track,
                                  trajectoryID: traj.uniqueId))
            case "dampen":
                // renderDampener draws every dampen at the END of the trajectory.
                out.append(Marker(kind: .dampen, time: start + traj.durTot,
                                  logFreq: traj.compute(1, logScale: true), layer: track, trajectoryID: traj.uniqueId))
            case "hammer-off", "hammer-on", "slide":
                // renderKrintin: the arrow sits at the pitch just BEFORE the articulation.
                let before = traj.compute(Swift.max(x - 0.01, 0), logScale: true)
                let kind: Marker.Kind = art.name == "hammer-off" ? .hammerOff
                    : art.name == "hammer-on" ? .hammerOn : .slide
                var text: String? = nil
                if kind == .slide {
                    text = traj.compute(x, logScale: true) > before ? "up" : "down"
                }
                out.append(Marker(kind: kind, time: start + frac * traj.durTot,
                                  logFreq: before, text: text, layer: track, trajectoryID: traj.uniqueId))
            default:
                continue
            }
        }
        // The krintin family (ids 7…10) gets one tick at its start naming the gesture; the web
        // shows only the arrows above, this is the canvas's own affordance.
        if (7...10).contains(traj.id) {
            out.append(Marker(kind: .krintin, time: start, logFreq: traj.compute(0, logScale: true),
                              text: traj.name, layer: track, trajectoryID: traj.uniqueId))
        }
        return out
    }

    // MARK: Vocal (renderConsonantSymbols, allDisplayVowels, allDisplayEndingConsonants)

    /// A diamond at the start when `"0.00"` is a consonant and at the end when `"1.00"` is
    /// (renderConsonantSymbols). Only the ending one carries text — its English transliteration,
    /// which is what `renderEndingConsonant` shows; the starting consonant is folded into the
    /// vowel label ("kā") and has no label of its own.
    static func consonantSymbols(_ traj: Trajectory, start: Double, track: Int) -> [Marker] {
        var out: [Marker] = []
        if let a = traj.articulations["0.00"], a.name == "consonant" {
            out.append(Marker(kind: .consonant, time: start, logFreq: traj.compute(0, logScale: true),
                              text: nil, layer: track, trajectoryID: traj.uniqueId))
        }
        if let b = traj.articulations["1.00"], b.name == "consonant" {
            out.append(Marker(kind: .consonant, time: start + traj.durTot,
                              logFreq: traj.compute(1, logScale: true),
                              text: b.engTrans ?? b.stroke, layer: track, trajectoryID: traj.uniqueId))
        }
        return out
    }

    /// One marker per syllable of the phrase's tier (PROP-8), at the start of its anchor trajectory
    /// and at that trajectory's first pitch. The text is the syllable's orthography, else its
    /// romanization; a syllable without text (a model's, which knows where but not what) has none
    /// and is drawn as a tick alone. A syllable whose anchor is not a sounding trajectory of the
    /// main string is skipped.
    static func syllableMarkers(_ phrase: Phrase, phraseIdx: Int, track t: Int) -> [Marker] {
        guard let syllables = phrase.syllables, !syllables.isEmpty, let main = phrase.trajectoryGrid.first else { return [] }
        let phraseStart = phrase.startTime ?? 0
        var at: [String: (time: Double, logFreq: Double)] = [:]
        var cursor = 0.0
        for traj in main {
            if traj.id != 12, let lf = traj.logFreqs.first { at[traj.uniqueId] = (phraseStart + cursor, lf) }
            cursor += traj.durTot
        }
        var out: [Marker] = []
        for syl in syllables {
            guard let a = at[syl.anchorTraj] else { continue }
            let written = [syl.orthography, syl.romanization].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && $0 != "·" }
            var m = Marker(kind: .syllable, time: a.time, logFreq: a.logFreq, text: written, layer: t,
                           trajectoryID: syl.anchorTraj, phraseIdx: phraseIdx)
            if let r = syl.romanization?.trimmingCharacters(in: .whitespaces), !r.isEmpty { m.romanization = r }
            out.append(m)
        }
        return out
    }

    /// piece.ts `allDisplayVowels` for one phrase: one label per `firstTrajIdxs` trajectory, at
    /// the first pitch, English transliteration with the starting consonant folded in ("kā").
    static func vowelLabels(_ phrase: Phrase, phraseIdx: Int, track t: Int, stringIdx s: Int) -> [Marker] {
        var out: [Marker] = []
        guard phrase.trajectoryGrid.indices.contains(s) else { return out }
        let phraseStart = phrase.startTime ?? 0
        for tIdx in phrase.firstTrajIdxs(stringIdx: s) {
            let traj = phrase.trajectoryGrid[s][tIdx]
            let time = phraseStart + (traj.startTime ?? 0)
            guard let logFreq = traj.logFreqs.first else { continue }
            var text = traj.vowelEngTrans ?? traj.vowel ?? ""
            if traj.startConsonant != nil, let art = traj.articulations["0.00"] {
                text = (art.engTrans ?? art.stroke ?? "") + text
            }
            out.append(Marker(kind: .vowel, time: time, logFreq: logFreq, text: text, layer: t,
                              trajectoryID: traj.uniqueId, phraseIdx: phraseIdx))
        }
        return out
    }

    // MARK: Sargam labels (allDisplaySargam + renderSargam)

    /// One label per pitch of every sounding trajectory, at the pitch's start within the
    /// trajectory (plus one at the end for the last pitch), skipping a label whose log-frequency
    /// equals the previous one's. `position` is the web's placement choice from the neighbours.
    static func sargamLabels(_ trajs: [Trajectory], starts: [Double], track t: Int,
                             phraseEnds: [Double]) -> [Marker] {
        struct Entry { var logFreq: Double; var time: Double; var text: String; var trajectoryID: String; var pitch: Pitch? = nil }
        var entries: [Entry] = []
        var lastLogFreq: Double? = nil
        for (i, traj) in trajs.enumerated() where traj.id != 12 {
            let durArray = traj.durArray ?? []
            let subDurs = durArray.map { $0 * traj.durTot }
            var timePts = getStarts(subDurs)
            timePts.append(traj.durTot)
            let logFreqs = traj.logFreqs
            guard !logFreqs.isEmpty else { continue }
            for (tpIdx, tp) in timePts.enumerated() {
                let time = tp + starts[i]
                let lfIdx = Swift.min(tpIdx, logFreqs.count - 1)
                let logFreq = logFreqs[lfIdx]
                if lastLogFreq != logFreq {
                    let pitch = traj.pitches[Swift.min(tpIdx, traj.pitches.count - 1)]
                    entries.append(Entry(logFreq: logFreq, time: time, text: pitch.sargamLetter, trajectoryID: traj.uniqueId, pitch: pitch))
                }
                lastLogFreq = logFreq
            }
        }
        let pwr = 1e5
        let roundedEnds = Set(phraseEnds.map { ($0 * pwr).rounded() })
        return entries.indices.map { idx in
            let s = entries[idx]
            var lastHigher = true
            var nextHigher = true
            if idx != 0 && idx != entries.count - 1 {
                lastHigher = entries[idx - 1].logFreq > s.logFreq
                nextHigher = entries[idx + 1].logFreq > s.logFreq
            }
            var pos: Int
            if lastHigher && nextHigher { pos = 0 }
            else if !lastHigher && !nextHigher { pos = 1 }
            else if lastHigher && !nextHigher { pos = 3 }
            else { pos = 2 }
            if roundedEnds.contains((s.time * pwr).rounded()) {
                pos = nextHigher ? 5 : 4
            }
            var m = Marker(kind: .sargamLabel, time: s.time, logFreq: s.logFreq, text: s.text,
                           layer: t, position: pos, trajectoryID: s.trajectoryID)
            m.pitch = s.pitch
            return m
        }
    }

    // MARK: Bols (allDisplayBols + renderBol)

    /// The stroke nickname ("da" / "ra") of every trajectory plucked at its start.
    static func bols(_ trajs: [Trajectory], starts: [Double], track t: Int) -> [Marker] {
        var out: [Marker] = []
        for (i, traj) in trajs.enumerated() {
            guard let art = traj.articulations["0.00"], art.name == "pluck",
                  let bol = art.strokeNickname, !bol.isEmpty,
                  let logFreq = traj.logFreqs.first, logFreq.isFinite else { continue }
            out.append(Marker(kind: .bol, time: starts[i], logFreq: logFreq, text: bol, layer: t, trajectoryID: traj.uniqueId))
        }
        return out
    }

    // MARK: Chikaris (renderChikari)

    /// Drawn on the main string's curve at that moment, or at the fundamental during silence.
    static func chikariMarkers(_ piece: Piece, track t: Int) -> [Marker] {
        let trajs = piece.allTrajectories(track: t, stringIdx: 0)
        let starts = trajectoryStarts(piece, track: t, stringIdx: 0)
        var out: [Marker] = []
        for phrase in piece.phraseGrid[t] {
            let phraseStart = phrase.startTime ?? 0
            for key in phrase.chikaris.keys.sorted() {
                guard let offset = jsNumber(key) ?? Double(key) else { continue }
                let time = phraseStart + offset
                var logFreq = log2(piece.raga.fundamental)
                // Binary search: `starts` is sorted, and a long piece has thousands of them.
                var lo = 0, hi = starts.count
                while lo < hi { let mid = (lo + hi) / 2; if starts[mid] <= time { lo = mid + 1 } else { hi = mid } }
                let idx = lo - 1
                if idx >= 0, trajs[idx].id != 12, trajs[idx].durTot > 0 {
                    let x = Swift.min(Swift.max((time - starts[idx]) / trajs[idx].durTot, 0), 1)
                    logFreq = trajs[idx].compute(x, logScale: true)
                }
                out.append(Marker(kind: .chikari, time: time, logFreq: logFreq, layer: t))
            }
        }
        return out
    }

    /// Every raga pitch across the spectrogram's range; sa and pa are ranked for emphasis.
    public static func sargamLines(_ raga: Raga) -> [SargamLine] {
        raga.getPitches(low: lineRange.low, high: lineRange.high).map { p in
            SargamLine(logFreq: p.logFreq, label: p.octavedSargamLetter,
                       rank: p.swara == 0 ? 0 : (p.swara == 4 ? 1 : 2), pitch: p)
        }
    }
}
