// ScoreDocument — a JSON form of a Score.
//
// Additive to the Score contract: nothing in Score.swift changes, and nothing here is needed to
// play a piece. It exists so that the same score can be handed to two implementations — this
// engine and the web app's worklets, running in an OfflineAudioContext — and their output
// compared. That means the shape has to be as readable from JavaScript as from Swift, which is
// why it is a hand-written document type rather than synthesised Codable over the model:
//
//   • instruments and articulation kinds are names, not integers, so a fixture can be read;
//   • a segment's pitch is normally a `sweep` — two frequencies in Hz and a point count — which
//     both sides expand the same way, instead of a few hundred log2 values nobody can check;
//   • every field that has a sensible default may be left out.
//
// `logFreq` is still accepted for a contour that is not a straight line in log2.

import Foundation

// MARK: - Document

public struct ScoreDocument: Codable, Sendable, Equatable {
    /// Stable identifier; also the fixture's file name and the name of the WAV rendered from it.
    public var name: String
    /// One sentence on what this score is for. Fixtures are read by people.
    public var summary: String
    /// How long a comparison render should be. Usually the score's duration.
    public var renderSeconds: Double
    public var duration: Double
    public var tracks: [Track]
    public var meterPulses: [Pulse]
    public var tuningTones: [Tone]

    public init(name: String, summary: String, renderSeconds: Double, duration: Double,
                tracks: [Track] = [], meterPulses: [Pulse] = [], tuningTones: [Tone] = []) {
        self.name = name
        self.summary = summary
        self.renderSeconds = renderSeconds
        self.duration = duration
        self.tracks = tracks
        self.meterPulses = meterPulses
        self.tuningTones = tuningTones
    }

    public struct Track: Codable, Sendable, Equatable {
        public var instrument: Instrument
        public var instrumentationName: String
        public var strings: [Strung]
        public var chikari: Chikari?

        public init(instrument: Instrument, instrumentationName: String,
                    strings: [Strung], chikari: Chikari? = nil) {
            self.instrument = instrument
            self.instrumentationName = instrumentationName
            self.strings = strings
            self.chikari = chikari
        }
    }

    /// Named `Strung` because `String` is taken and `ScoreString` belongs to the model.
    public struct Strung: Codable, Sendable, Equatable {
        public var segments: [Segment]
        public init(segments: [Segment]) { self.segments = segments }
    }

    public struct Segment: Codable, Sendable, Equatable {
        public var start: Double
        public var duration: Double
        public var silent: Bool
        /// A straight line in log2 between two frequencies in Hz, sampled at `points`.
        public var sweep: Sweep?
        /// An explicit log2(Hz) contour, for shapes a sweep cannot describe.
        public var logFreq: [Double]?
        public var gain: [Double]?
        public var articulations: [Articulation]
        public var vowelIndex: Int32?
        public var fromSilence: Bool
        public var toSilence: Bool
        public var trajectoryID: Int32

        public init(start: Double, duration: Double, silent: Bool = false,
                    sweep: Sweep? = nil, logFreq: [Double]? = nil, gain: [Double]? = nil,
                    articulations: [Articulation] = [], vowelIndex: Int32? = nil,
                    fromSilence: Bool = false, toSilence: Bool = false,
                    trajectoryID: Int32 = 0) {
            self.start = start
            self.duration = duration
            self.silent = silent
            self.sweep = sweep
            self.logFreq = logFreq
            self.gain = gain
            self.articulations = articulations
            self.vowelIndex = vowelIndex
            self.fromSilence = fromSilence
            self.toSilence = toSilence
            self.trajectoryID = trajectoryID
        }

        private enum CodingKeys: String, CodingKey {
            case start, duration, silent, sweep, logFreq, gain, articulations
            case vowelIndex, fromSilence, toSilence, trajectoryID
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            start = try c.decode(Double.self, forKey: .start)
            duration = try c.decode(Double.self, forKey: .duration)
            silent = try c.decodeIfPresent(Bool.self, forKey: .silent) ?? false
            sweep = try c.decodeIfPresent(Sweep.self, forKey: .sweep)
            logFreq = try c.decodeIfPresent([Double].self, forKey: .logFreq)
            gain = try c.decodeIfPresent([Double].self, forKey: .gain)
            articulations = try c.decodeIfPresent([Articulation].self, forKey: .articulations) ?? []
            vowelIndex = try c.decodeIfPresent(Int32.self, forKey: .vowelIndex)
            fromSilence = try c.decodeIfPresent(Bool.self, forKey: .fromSilence) ?? false
            toSilence = try c.decodeIfPresent(Bool.self, forKey: .toSilence) ?? false
            trajectoryID = try c.decodeIfPresent(Int32.self, forKey: .trajectoryID) ?? 0
        }
    }

    /// A straight line in log2 from `fromHz` to `toHz`, sampled at `points` uniformly spaced
    /// instants across the segment. `points` must be at least 2.
    public struct Sweep: Codable, Sendable, Equatable {
        public var fromHz: Double
        public var toHz: Double
        public var points: Int

        public init(fromHz: Double, toHz: Double, points: Int) {
            self.fromHz = fromHz
            self.toHz = toHz
            self.points = max(2, points)
        }

        /// The control points, in log2(Hz). Both implementations expand a sweep this way.
        public var contour: [Double] {
            let a = log2(fromHz), b = log2(toHz)
            let n = max(2, points)
            return (0..<n).map { a + (b - a) * Double($0) / Double(n - 1) }
        }
    }

    public struct Articulation: Codable, Sendable, Equatable {
        public var time: Double
        public var kind: Kind
        public var amplitude: Double
        public init(time: Double, kind: Kind, amplitude: Double) {
            self.time = time
            self.kind = kind
            self.amplitude = amplitude
        }

        public enum Kind: String, Codable, Sendable {
            case pluck, hammerOn, hammerOff, slide, dampen, consonant

            public var articulationKind: ArticulationKind {
                switch self {
                case .pluck: return .pluck
                case .hammerOn: return .hammerOn
                case .hammerOff: return .hammerOff
                case .slide: return .slide
                case .dampen: return .dampen
                case .consonant: return .consonant
                }
            }
        }
    }

    public struct Chikari: Codable, Sendable, Equatable {
        public var frequencies: [Double]
        public var strums: [Strum]
        public init(frequencies: [Double], strums: [Strum]) {
            self.frequencies = frequencies
            self.strums = strums
        }

        public struct Strum: Codable, Sendable, Equatable {
            public var time: Double
            public var stringMask: UInt8
            public var strumDelay: Double
            public var amplitude: Double
            public init(time: Double, stringMask: UInt8 = 0b1111,
                        strumDelay: Double = 0.01, amplitude: Double = 0.5) {
                self.time = time
                self.stringMask = stringMask
                self.strumDelay = strumDelay
                self.amplitude = amplitude
            }
        }
    }

    public struct Pulse: Codable, Sendable, Equatable {
        public var time: Double
        public var isVibhag: Bool
        public init(time: Double, isVibhag: Bool) {
            self.time = time
            self.isVibhag = isVibhag
        }
    }

    public struct Tone: Codable, Sendable, Equatable {
        public var frequency: Double
        public var label: String
        public init(frequency: Double, label: String) {
            self.frequency = frequency
            self.label = label
        }
    }

    public enum Instrument: String, Codable, Sendable {
        case sitar, sarangi, vocalMale, vocalFemale

        public var scoreInstrument: ScoreInstrument {
            switch self {
            case .sitar: return .sitar
            case .sarangi: return .sarangi
            case .vocalMale: return .vocalMale
            case .vocalFemale: return .vocalFemale
            }
        }
    }
}

// MARK: - Building a Score

public extension ScoreDocument {
    /// The playable score this document describes.
    func makeScore() -> Score {
        Score(duration: duration,
              tracks: tracks.map { track in
                  ScoreTrack(instrument: track.instrument.scoreInstrument,
                             instrumentationName: track.instrumentationName,
                             strings: track.strings.map { s in
                                 ScoreString(segments: s.segments.map(Self.makeSegment))
                             },
                             chikari: track.chikari.map { c in
                                 ChikariPart(frequencies: c.frequencies,
                                             strums: c.strums.map {
                                                 ChikariStrum(time: $0.time,
                                                              stringMask: $0.stringMask,
                                                              strumDelay: $0.strumDelay,
                                                              amplitude: Float($0.amplitude))
                                             })
                             })
              },
              meterPulses: meterPulses.map { MeterPulse(time: $0.time, isVibhag: $0.isVibhag) },
              tuningTones: tuningTones.map { TuningTone(frequency: $0.frequency, label: $0.label) })
    }

    private static func makeSegment(_ s: Segment) -> ScoreSegment {
        let contour: [Float]
        if let sweep = s.sweep {
            contour = sweep.contour.map(Float.init)
        } else if let explicit = s.logFreq {
            contour = explicit.map(Float.init)
        } else {
            contour = []
        }
        return ScoreSegment(start: s.start,
                            duration: s.duration,
                            silent: s.silent,
                            logFreq: s.silent ? [] : contour,
                            gain: s.gain.map { $0.map(Float.init) },
                            articulations: s.articulations.map {
                                ScoreArticulation(time: $0.time,
                                                  kind: $0.kind.articulationKind,
                                                  amplitude: Float($0.amplitude))
                            },
                            vowel: s.vowelIndex,
                            fromSilence: s.fromSilence,
                            toSilence: s.toSilence,
                            trajectoryID: s.trajectoryID)
    }
}

// MARK: - JSON

public extension ScoreDocument {
    static func decode(_ data: Data) throws -> ScoreDocument {
        try JSONDecoder().decode(ScoreDocument.self, from: data)
    }

    static func load(contentsOf url: URL) throws -> ScoreDocument {
        try decode(Data(contentsOf: url))
    }

    /// Pretty, key-sorted JSON — these files live in the repository and get read in diffs.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
