// ScoreBuilder — compiles a Piece into the playback Score (IDTAPScore).
//
// This is the port of the scheduling half of Synths.vue: what the web app does with WebAudio
// parameter curves the moment you press play, done once, ahead of time, into plain data. The
// engine never sees a Trajectory; it sees log2-Hz control points, absolute-time articulations,
// chikari strums and metronome pulses.

import Foundation
import IDTAPScore

public enum ScoreBuilder {

    /// Spacing of the `logFreq` / `gain` control points in seconds. The web app used 20 ms
    /// (`valueDur`); 5 ms keeps fast krintin steps sharp and a 30-minute string under 2 MB.
    public static let defaultSampleInterval = 0.005

    /// Web amplitude defaults per articulation (Synths.vue `playSitarArticulations`). Dampen
    /// is a filter gesture there, not a burst; it carries no amplitude.
    public static let articulationAmplitudes: [String: Float] = [
        "pluck": 0.5, "hammer-off": 0.5, "hammer-on": 0.3, "slide": 0.1,
    ]

    /// The transcription's vowel spellings in the order the engine's formant table expects
    /// (`idtap_vowel_index`, vowels.cpp). Core must not link IDTAPDSP, so the table lives twice;
    /// `VowelTableTests` in IDTAPAudioTests pins the two together.
    public static let vowelNames = ["a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"]

    public static func vowelIndex(_ vowel: String?) -> Int32? {
        guard let vowel, let i = vowelNames.firstIndex(of: vowel) else { return nil }
        return Int32(i)
    }

    /// The synthesised voice that stands in for an instrumentation. Only four are synthesised;
    /// the rest map to the nearest: plucked → sitar, bowed/blown/sustained → sarangi.
    public static func voice(for instrument: Instrument) -> ScoreInstrument {
        switch instrument {
        case .sitar: return .sitar
        case .sarangi: return .sarangi
        case .vocalM: return .vocalMale
        case .vocalF: return .vocalFemale
        case .violin, .esraj, .bansuri, .shehnai, .harmonium: return .sarangi
        case .rabab, .santoor, .sarod, .surbahar, .veenaSaraswati, .veenaVichitra, .veenaRudraBin:
            return .sitar
        }
    }

    // MARK: - Build

    public static func build(_ piece: Piece,
                             sampleInterval: Double = defaultSampleInterval) -> Score {
        let tracks = piece.instrumentation.indices.map { t in
            buildTrack(piece, track: t, sampleInterval: sampleInterval)
        }
        return Score(duration: piece.durTot ?? 0,
                     tracks: tracks,
                     meterPulses: meterPulses(piece.meters),
                     tuningTones: tuningTones(piece.raga))
    }

    static func buildTrack(_ piece: Piece, track t: Int, sampleInterval: Double) -> ScoreTrack {
        let instrument = piece.instrumentation[t]
        let voice = voice(for: instrument)
        let stringCount = instrument.isPolyphonic ? 2 : 1
        let strings = (0..<stringCount).map { s in
            buildString(piece.allTrajectories(track: t, stringIdx: s),
                        instrument: instrument, sampleInterval: sampleInterval)
        }
        var chikari: ChikariPart? = nil
        if voice == .sitar {
            chikari = chikariPart(piece, track: t)
        }
        return ScoreTrack(instrument: voice,
                          instrumentationName: instrument.rawValue,
                          strings: strings,
                          chikari: chikari)
    }

    /// One string: the trajectories laid end to end, exactly as Synths.vue times them
    /// (`getStarts(trajs.map(t => t.durTot))`), so the audio and the model never disagree about
    /// where a trajectory starts even when a phrase's stored startTime has drifted.
    static func buildString(_ trajs: [Trajectory],
                            instrument: Instrument,
                            sampleInterval: Double) -> ScoreString {
        var segments: [ScoreSegment] = []
        segments.reserveCapacity(trajs.count)
        var start = 0.0
        let usesGain = instrument.isVocal || voice(for: instrument) == .sarangi
        for (i, traj) in trajs.enumerated() {
            defer { start += traj.durTot }
            guard traj.durTot > 0, traj.durTot.isFinite else { continue }
            if traj.id == 12 {
                segments.append(ScoreSegment(start: start, duration: traj.durTot, silent: true,
                                             trajectoryID: 12))
                continue
            }
            let count = Swift.max(2, Int((traj.durTot / sampleInterval).rounded()))
            var logFreq = [Float](repeating: 0, count: count)
            for k in 0..<count {
                logFreq[k] = Float(traj.compute(Double(k) / Double(count - 1), logScale: true))
            }
            var gain: [Float]? = nil
            if usesGain, let automation = traj.automation {
                var g = [Float](repeating: 1, count: count)
                var unity = true
                for k in 0..<count {
                    let v = automation.valueAtX(Double(k) / Double(count - 1))
                    g[k] = Float(v)
                    if v != 1 { unity = false }
                }
                if !unity { gain = g }
            }
            let fromSilence = i == 0 || trajs[i - 1].id == 12
            let toSilence = i == trajs.count - 1 || trajs[i + 1].id == 12
            segments.append(ScoreSegment(
                start: start,
                duration: traj.durTot,
                silent: false,
                logFreq: logFreq,
                gain: gain,
                articulations: articulations(traj, start: start),
                vowel: instrument.isVocal ? vowelIndex(traj.vowel) : nil,
                fromSilence: fromSilence,
                toSilence: toSilence,
                trajectoryID: Int32(traj.id)))
        }
        return ScoreString(segments: segments)
    }

    /// `"0.00"`-style keys are fractions of the trajectory; resolve them to absolute seconds.
    static func articulations(_ traj: Trajectory, start: Double) -> [ScoreArticulation] {
        var out: [ScoreArticulation] = []
        for (key, art) in traj.articulations {
            guard let frac = jsNumber(key) ?? Double(key), let kind = kind(of: art.name) else { continue }
            out.append(ScoreArticulation(time: start + frac * traj.durTot,
                                         kind: kind,
                                         amplitude: articulationAmplitudes[art.name] ?? 0))
        }
        return out.sorted { $0.time < $1.time }
    }

    static func kind(of name: String) -> ArticulationKind? {
        switch name {
        case "pluck": return .pluck
        case "hammer-on": return .hammerOn
        case "hammer-off": return .hammerOff
        case "slide": return .slide
        case "dampen": return .dampen
        case "consonant": return .consonant
        default: return nil
        }
    }

    /// Drone frequencies come from the raga (PROP-3), strums from every chikari key on every
    /// phrase at `phrase.startTime + key` (piece.ts:1176, Synths.vue `playSitarTrajs`). All four
    /// strings are struck, as the web does.
    static func chikariPart(_ piece: Piece, track t: Int) -> ChikariPart {
        let frequencies = piece.raga.chikariPitches.compactMap { $0?.frequency }
        let mask = UInt8(truncatingIfNeeded: (1 << frequencies.count) - 1)
        var strums: [ChikariStrum] = []
        for phrase in piece.phraseGrid[t] {
            let base = phrase.startTime ?? 0
            for key in phrase.chikaris.keys {
                guard let offset = jsNumber(key) ?? Double(key) else { continue }
                strums.append(ChikariStrum(time: base + offset, stringMask: mask))
            }
        }
        strums.sort { $0.time < $1.time }
        return ChikariPart(frequencies: frequencies, strums: strums)
    }

    /// Metronome pulses (Synths.vue `scheduleMetronome`): every matra-level pulse
    /// (`lowestLayer == 0`) of every meter; a pulse is a vibhag when its index within the cycle is
    /// a vibhag boundary of `hierarchy[0]` (or of the tala preset when the meter has a name).
    public static func meterPulses(_ meters: [Meter]) -> [MeterPulse] {
        var out: [MeterPulse] = []
        for m in meters {
            var vibhagStructure = m.hierarchy.first?.segmentsOrNil
            if vibhagStructure == nil, let name = m.talaName,
               let preset = Meter.talaPresets[name] {
                vibhagStructure = preset.hierarchy.first?.segmentsOrNil
            }
            var vibhagIndices = Set<Int>()
            var matrasPerCycle = 0
            if let structure = vibhagStructure {
                var cumSum = 0
                vibhagIndices.insert(0)
                for v in structure {
                    cumSum += v
                    vibhagIndices.insert(cumSum)
                }
                matrasPerCycle = cumSum
            }
            var matraIdx = 0
            for pulse in m.allPulses where pulse.lowestLayer == 0 {
                let indexInCycle = matrasPerCycle > 0 ? matraIdx % matrasPerCycle : 0
                out.append(MeterPulse(time: pulse.realTime, isVibhag: vibhagIndices.contains(indexInCycle)))
                matraIdx += 1
            }
        }
        return out.sorted { $0.time < $1.time }
    }

    /// One tone per degree of the raga in the octave above the fundamental, Sa first.
    public static func tuningTones(_ raga: Raga) -> [TuningTone] {
        let f = raga.fundamental
        guard f > 0 else { return [] }
        return raga.getPitches(low: f, high: f * 2)
            .filter { $0.frequency < f * 2 * (1 - 1e-9) }
            .map { TuningTone(frequency: $0.frequency, label: $0.sargamLetter) }
    }
}
