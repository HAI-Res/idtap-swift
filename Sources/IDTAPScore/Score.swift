// IDTAPScore — the playback score.
//
// This is the ONE contract between the model (IDTAPCore) and the audio engine (IDTAPAudio /
// IDTAPDSP). Core compiles a Piece into a Score; the engine plays a Score. Neither side knows
// the other's types. Keep this file free of dependencies and of behaviour: it is data.
//
// Conventions
//   • All times are seconds of MUSICAL time (recording time), absolute from the start of the
//     piece. The engine maps musical time to output samples through the transport's speed.
//   • Pitch is carried as log2(frequency in Hz) so linear interpolation is geometric in Hz,
//     which is what the trajectory shapes are defined in (Trajectory.compute works in log2).
//   • A segment's `logFreq` control points are UNIFORMLY spaced across [start, start+duration]:
//     point i sits at start + duration * i / (count - 1). The engine interpolates linearly between
//     them. Core picks the density (5 ms is plenty; a 30-minute string is ~1.4 MB of Float).
//   • Articulations carry absolute times. The web app stored them as normalised keys ("0.00",
//     "1.00") on the trajectory; Core resolves them to seconds so the engine never sees the
//     trajectory.
//   • Changing this file is a two-worker event. Add fields with defaults; do not rename.

public struct Score: Sendable, Equatable {
    /// Total duration in seconds of musical time (Piece.durTot).
    public var duration: Double
    /// One per instrument track, in the piece's track order.
    public var tracks: [ScoreTrack]
    /// Meter pulses for the metronome, absolute times, all meters merged and sorted.
    public var meterPulses: [MeterPulse]
    /// Tones for the tuning sines, one per sargam degree of the raga (Hz), fundamental included.
    public var tuningTones: [TuningTone]

    public init(duration: Double,
                tracks: [ScoreTrack] = [],
                meterPulses: [MeterPulse] = [],
                tuningTones: [TuningTone] = []) {
        self.duration = duration
        self.tracks = tracks
        self.meterPulses = meterPulses
        self.tuningTones = tuningTones
    }
}

/// Mirrors the web app's Instrument enum for the four synthesised instruments. Other
/// instrumentations (sarod, veena…) are transcribed but not synthesised; Core maps them to the
/// nearest voice (plucked → sitar) and records the original name on the track.
public enum ScoreInstrument: Int32, Sendable, Codable, CaseIterable {
    case sitar = 0
    case sarangi = 1
    case vocalMale = 2
    case vocalFemale = 3
}

public struct ScoreTrack: Sendable, Equatable {
    public var instrument: ScoreInstrument
    /// The instrumentation name as stored in the piece (e.g. "Sitar", "Vocal (M)", "Sarod").
    public var instrumentationName: String
    /// strings[0] is the main string; strings[1] the jor (sitar) or second string (sarangi).
    /// Vocal tracks have exactly one.
    public var strings: [ScoreString]
    /// Drone strings, sitar only.
    public var chikari: ChikariPart?

    public init(instrument: ScoreInstrument,
                instrumentationName: String,
                strings: [ScoreString],
                chikari: ChikariPart? = nil) {
        self.instrument = instrument
        self.instrumentationName = instrumentationName
        self.strings = strings
        self.chikari = chikari
    }
}

public struct ScoreString: Sendable, Equatable {
    /// Sorted by start, non-overlapping. Silent gaps are explicit segments with `silent == true`
    /// so the engine can shape envelopes at boundaries without looking ahead.
    public var segments: [ScoreSegment]
    public init(segments: [ScoreSegment]) { self.segments = segments }
}

/// A consonant sung at the start (onset) or end (coda) of a vocal segment: the engine's
/// `idtap_consonant`. Times are seconds, frequencies Hz.
public struct ScoreConsonant: Sendable, Equatable {
    public enum Kind: Int32, Sendable { case stop = 1, nasal, fricative, approximant, affricate, aspirate, tap }
    public var kind: Kind
    public var voiced: Bool
    /// F1…F3 the vowel's formants move from (onset) or to (coda). 0 leaves that formant alone.
    public var locus: [Float]
    public var noiseHz: Float
    public var noiseBw: Float
    /// 1 = a full sibilant.
    public var noiseGain: Float
    /// Closure, murmur or frication length.
    public var hold: Float
    /// Aspiration after the release.
    public var vot: Float
    /// Locus → vowel.
    public var transition: Float

    public init(kind: Kind, voiced: Bool, locus: [Float], noiseHz: Float = 0, noiseBw: Float = 0, noiseGain: Float = 0,
                hold: Float, vot: Float = 0, transition: Float = 0.05) {
        self.kind = kind; self.voiced = voiced; self.locus = locus
        self.noiseHz = noiseHz; self.noiseBw = noiseBw; self.noiseGain = noiseGain
        self.hold = hold; self.vot = vot; self.transition = transition
    }
}

public struct ScoreSegment: Sendable, Equatable {
    public var start: Double
    public var duration: Double
    public var silent: Bool
    /// log2(Hz) control points, uniformly spaced across the segment. Empty when silent.
    /// Count ≥ 2 when not silent.
    public var logFreq: [Float]
    /// Optional gain automation (0…1), uniformly spaced like `logFreq`. Vocal tracks use it;
    /// nil means unity.
    public var gain: [Float]?
    /// Sorted by time.
    public var articulations: [ScoreArticulation]
    /// Vocal only: index into the engine's vowel formant table (see VowelTable in IDTAPDSP).
    /// nil means the neutral vowel.
    public var vowel: Int32?
    /// True when the previous / next segment on this string is silent (or absent). The engine
    /// uses these to fade in / out instead of clicking.
    public var fromSilence: Bool
    public var toSilence: Bool
    /// Trajectory id from the model (0…13), for debugging and for engine heuristics such as
    /// the krintin family (7…10) which are stepwise, not glides.
    public var trajectoryID: Int32
    /// Vocal only: F1, F2, F3 (Hz) at uniformly spaced points across the segment, three floats per
    /// point, replacing the vowel table's frequencies. nil = the table (`vowel`).
    public var formants: [Float]? = nil
    /// Vocal only: the consonant sung at the start of the segment, and the one sung into its end.
    public var onset: ScoreConsonant? = nil
    public var coda: ScoreConsonant? = nil
    /// A syllable may run over several segments: seconds of it before this segment's start and after
    /// its end. Every segment of the syllable carries the onset and the coda.
    public var syllableBefore: Double = 0
    public var syllableAfter: Double = 0
    /// Legato: this syllable's onset began inside the note before, which carries it as `nextOnset`.
    public var onsetAnticipated = false
    public var nextOnset: ScoreConsonant? = nil

    public init(start: Double,
                duration: Double,
                silent: Bool = false,
                logFreq: [Float] = [],
                gain: [Float]? = nil,
                articulations: [ScoreArticulation] = [],
                vowel: Int32? = nil,
                fromSilence: Bool = false,
                toSilence: Bool = false,
                trajectoryID: Int32 = 0) {
        self.start = start
        self.duration = duration
        self.silent = silent
        self.logFreq = logFreq
        self.gain = gain
        self.articulations = articulations
        self.vowel = vowel
        self.fromSilence = fromSilence
        self.toSilence = toSilence
        self.trajectoryID = trajectoryID
    }

    public var end: Double { start + duration }
}

public enum ArticulationKind: Int32, Sendable, Codable {
    case pluck = 0
    case hammerOn = 1
    case hammerOff = 2
    case slide = 3
    case dampen = 4
    /// Vocal consonant boundary; the engine may use it for a short aspiration burst later.
    case consonant = 5
}

public struct ScoreArticulation: Sendable, Equatable {
    /// Absolute musical time in seconds.
    public var time: Double
    public var kind: ArticulationKind
    /// 0…1; Core applies the web app's defaults (pluck 0.5, hammer-off 0.5, hammer-on 0.3,
    /// slide 0.1). Dampen ignores it.
    public var amplitude: Float
    public init(time: Double, kind: ArticulationKind, amplitude: Float) {
        self.time = time
        self.kind = kind
        self.amplitude = amplitude
    }
}

public struct ChikariPart: Sendable, Equatable {
    /// Up to four drone string frequencies in Hz (raga.chikariPitches at the piece fundamental).
    public var frequencies: [Double]
    /// Sorted by time.
    public var strums: [ChikariStrum]
    public init(frequencies: [Double], strums: [ChikariStrum]) {
        self.frequencies = frequencies
        self.strums = strums
    }
}

public struct ChikariStrum: Sendable, Equatable {
    public var time: Double
    /// Bit i set means string i is struck. 0b1111 strikes all four.
    public var stringMask: UInt8
    /// Delay between successive struck strings, seconds (web default 0.01).
    public var strumDelay: Double
    public var amplitude: Float
    public init(time: Double, stringMask: UInt8 = 0b1111, strumDelay: Double = 0.01, amplitude: Float = 0.5) {
        self.time = time
        self.stringMask = stringMask
        self.strumDelay = strumDelay
        self.amplitude = amplitude
    }
}

public struct MeterPulse: Sendable, Equatable {
    public var time: Double
    /// Vibhag (section) boundary → lower, fuller click. Otherwise a matra click.
    public var isVibhag: Bool
    public init(time: Double, isVibhag: Bool) {
        self.time = time
        self.isVibhag = isVibhag
    }
}

public struct TuningTone: Sendable, Equatable {
    public var frequency: Double
    /// Sargam letter for display ("S", "r", "R", …).
    public var label: String
    public init(frequency: Double, label: String) {
        self.frequency = frequency
        self.label = label
    }
}

// MARK: - Convenience

public extension ScoreSegment {
    /// Linear interpolation of the log-frequency control points at absolute time `t`.
    /// Returns nil for silent segments or when `t` is outside the segment.
    func logFreq(at t: Double) -> Float? {
        guard !silent, logFreq.count >= 2, duration > 0, t >= start, t <= end else { return nil }
        let x = (t - start) / duration * Double(logFreq.count - 1)
        let i = min(Int(x), logFreq.count - 2)
        let f = Float(x - Double(i))
        return logFreq[i] * (1 - f) + logFreq[i + 1] * f
    }
}
