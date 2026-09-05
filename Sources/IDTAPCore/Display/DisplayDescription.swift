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
        public init(id: String, track: Int, string: Int, points: [Point], trajectoryID: Int32, isSilent: Bool) {
            self.id = id; self.track = track; self.string = string; self.points = points
            self.trajectoryID = trajectoryID; self.isSilent = isSilent
        }
    }

    public struct SargamLine: Equatable, Sendable {
        public var logFreq: Double
        public var label: String
        /// 0 = sa, 1 = pa, 2 = other.
        public var rank: Int
        public init(logFreq: Double, label: String, rank: Int) {
            self.logFreq = logFreq; self.label = label; self.rank = rank
        }
    }

    public struct Marker: Equatable, Sendable {
        public enum Kind: Sendable, Equatable {
            case pluck, dampen, hammerOn, hammerOff, slide, krintin, chikari, phraseDivision,
                 sectionStart, meterPulse, sargamLabel, vowel, consonant, bol
        }
        public var kind: Kind
        public var time: Double
        /// nil = spans the full height (phrase divisions, meter pulses).
        public var logFreq: Double?
        public var text: String?
        /// Meter layer for pulses; track index for everything else.
        public var layer: Int
        public init(kind: Kind, time: Double, logFreq: Double? = nil, text: String? = nil, layer: Int = 0) {
            self.kind = kind; self.time = time; self.logFreq = logFreq; self.text = text; self.layer = layer
        }
    }

    public var duration: Double
    public var trajectories: [Polyline]
    public var sargamLines: [SargamLine]
    public var markers: [Marker]

    public init(duration: Double,
                trajectories: [Polyline] = [],
                sargamLines: [SargamLine] = [],
                markers: [Marker] = []) {
        self.duration = duration
        self.trajectories = trajectories
        self.sargamLines = sargamLines
        self.markers = markers
    }

    // MARK: - Builder

    /// The web's `minDrawDur` (EditorComponent.vue:683).
    public static let defaultMinDrawDur = 0.01

    /// The spectrogram's frequency range, which is also the sargam-line range.
    public static let lineRange = (low: 75.0, high: 2400.0)

    public static func build(_ piece: Piece, minDrawDur: Double = defaultMinDrawDur) -> DisplayDescription {
        var trajectories: [Polyline] = []
        var markers: [Marker] = []

        for t in piece.phraseGrid.indices {
            let instrument = piece.instrumentation.indices.contains(t) ? piece.instrumentation[t] : .sitar
            let stringCount = instrument.isPolyphonic ? 2 : 1
            for phrase in piece.phraseGrid[t] {
                let phraseStart = phrase.startTime ?? 0
                markers.append(Marker(kind: .phraseDivision, time: phraseStart, layer: t))
                if phrase.isSectionStart == true {
                    markers.append(Marker(kind: .sectionStart, time: phraseStart, layer: t))
                }
                for key in phrase.chikaris.keys.sorted() {
                    guard let offset = jsNumber(key) ?? Double(key) else { continue }
                    markers.append(Marker(kind: .chikari, time: phraseStart + offset, layer: t))
                }
                for s in 0..<Swift.min(stringCount, phrase.trajectoryGrid.count) {
                    var cursor = 0.0
                    for traj in phrase.trajectoryGrid[s] {
                        let start = phraseStart + cursor
                        cursor += traj.durTot
                        if traj.id == 12 {
                            trajectories.append(Polyline(id: traj.uniqueId, track: t, string: s, points: [],
                                                           trajectoryID: 12, isSilent: true))
                            continue
                        }
                        trajectories.append(Polyline(id: traj.uniqueId, track: t, string: s,
                                                       points: sample(traj, start: start, minDrawDur: minDrawDur),
                                                       trajectoryID: Int32(traj.id), isSilent: false))
                        markers.append(contentsOf: articulationMarkers(traj, start: start, track: t))
                        if instrument.isVocal {
                            markers.append(contentsOf: vocalMarkers(traj, start: start, track: t))
                        }
                    }
                }
            }
        }

        for m in piece.meters {
            for pulse in m.allPulses {
                markers.append(Marker(kind: .meterPulse, time: pulse.realTime,
                                      layer: pulse.lowestLayer ?? 0))
            }
        }

        markers.sort { $0.time < $1.time }
        return DisplayDescription(duration: piece.durTot ?? 0,
                                  trajectories: trajectories,
                                  sargamLines: sargamLines(piece.raga),
                                  markers: markers)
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

    static func articulationMarkers(_ traj: Trajectory, start: Double, track: Int) -> [Marker] {
        var out: [Marker] = []
        for (key, art) in traj.articulations {
            guard let frac = jsNumber(key) ?? Double(key) else { continue }
            let kind: Marker.Kind
            switch art.name {
            case "pluck": kind = .pluck
            case "dampen": kind = .dampen
            case "hammer-on": kind = .hammerOn
            case "hammer-off": kind = .hammerOff
            case "slide": kind = .slide
            // Vocal consonants exist both as articulations and as the trajectory's
            // start/endConsonant fields; `vocalMarkers` draws them with their text.
            default: continue
            }
            let x = Swift.min(Swift.max(frac, 0), 1)
            out.append(Marker(kind: kind, time: start + frac * traj.durTot,
                              logFreq: traj.compute(x, logScale: true),
                              text: art.stroke, layer: track))
        }
        return out
    }

    static func vocalMarkers(_ traj: Trajectory, start: Double, track: Int) -> [Marker] {
        var out: [Marker] = []
        let lf0 = traj.compute(0, logScale: true)
        if let v = traj.vowel {
            out.append(Marker(kind: .vowel, time: start, logFreq: lf0, text: v, layer: track))
        }
        if let c = traj.startConsonant {
            out.append(Marker(kind: .consonant, time: start, logFreq: lf0, text: c, layer: track))
        }
        if let c = traj.endConsonant {
            out.append(Marker(kind: .consonant, time: start + traj.durTot,
                              logFreq: traj.compute(1, logScale: true), text: c, layer: track))
        }
        return out
    }

    /// Every raga pitch across the spectrogram's range; sa and pa are ranked for emphasis.
    public static func sargamLines(_ raga: Raga) -> [SargamLine] {
        raga.getPitches(low: lineRange.low, high: lineRange.high).map { p in
            SargamLine(logFreq: p.logFreq, label: p.sargamLetter,
                       rank: p.swara == 0 ? 0 : (p.swara == 4 ? 1 : 2))
        }
    }
}
