// ScoreMarshal — Score (Swift) → idtap_score (C).
//
// Every array the C structs point at is allocated with UnsafeMutablePointer.allocate and freed
// after `body` returns. The engine copies on set, so nothing here outlives the call.

import Foundation
import IDTAPDSP
import IDTAPScore

enum ScoreMarshal {
    private final class Arena {
        private var frees: [() -> Void] = []
        func array<T>(_ values: [T]) -> UnsafePointer<T>? {
            if values.isEmpty { return nil }
            let p = UnsafeMutablePointer<T>.allocate(capacity: values.count)
            p.initialize(from: values, count: values.count)
            let n = values.count
            frees.append { p.deinitialize(count: n); p.deallocate() }
            return UnsafePointer(p)
        }
        func one<T>(_ value: T) -> UnsafePointer<T> {
            let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
            p.initialize(to: value)
            frees.append { p.deinitialize(count: 1); p.deallocate() }
            return UnsafePointer(p)
        }
        deinit { for f in frees.reversed() { f() } }
    }

    static func withCScore<R>(_ score: Score, _ body: (UnsafePointer<idtap_score>) -> R) -> R {
        let arena = Arena()

        func marshal(_ c: ScoreConsonant?) -> idtap_consonant {
            guard let c else { return idtap_consonant() }
            let l = c.locus + [Float](repeating: 0, count: max(0, 3 - c.locus.count))
            return idtap_consonant(kind: c.kind.rawValue, voiced: c.voiced ? 1 : 0, locus: (l[0], l[1], l[2]),
                                   noise_hz: c.noiseHz, noise_bw: c.noiseBw, noise_gain: c.noiseGain,
                                   hold: c.hold, vot: c.vot, transition: c.transition)
        }

        func marshal(_ seg: ScoreSegment) -> idtap_segment {
            let arts = seg.articulations.map {
                idtap_articulation(time: $0.time, kind: $0.kind.rawValue, amplitude: $0.amplitude)
            }
            return idtap_segment(
                start: seg.start, duration: seg.duration, silent: seg.silent ? 1 : 0,
                log_freq: arena.array(seg.logFreq), log_freq_count: Int32(seg.logFreq.count),
                gain: seg.gain.flatMap { arena.array($0) }, gain_count: Int32(seg.gain?.count ?? 0),
                articulations: arena.array(arts), articulation_count: Int32(arts.count),
                vowel: seg.vowel ?? -1,
                from_silence: seg.fromSilence ? 1 : 0, to_silence: seg.toSilence ? 1 : 0,
                trajectory_id: seg.trajectoryID,
                formants: seg.formants.flatMap { arena.array($0) }, formant_count: Int32((seg.formants?.count ?? 0) / 3),
                onset: marshal(seg.onset), coda: marshal(seg.coda),
                syllable_before: Float(seg.syllableBefore), syllable_after: Float(seg.syllableAfter),
                onset_anticipated: seg.onsetAnticipated ? 1 : 0, next_onset: marshal(seg.nextOnset))
        }

        func marshal(_ ch: ChikariPart) -> idtap_chikari {
            var c = idtap_chikari()
            let freqs = Array(ch.frequencies.prefix(4))
            withUnsafeMutableBytes(of: &c.frequencies) { raw in
                let p = raw.bindMemory(to: Double.self)
                for (i, f) in freqs.enumerated() { p[i] = f }
            }
            c.frequency_count = Int32(freqs.count)
            let strums = ch.strums.map {
                idtap_chikari_strum(time: $0.time, string_mask: $0.stringMask,
                                    strum_delay: $0.strumDelay, amplitude: $0.amplitude)
            }
            c.strums = arena.array(strums)
            c.strum_count = Int32(strums.count)
            return c
        }

        let tracks: [idtap_track] = score.tracks.map { track in
            let strings: [idtap_string] = track.strings.map { s in
                let segs = s.segments.map(marshal)
                return idtap_string(segments: arena.array(segs), segment_count: Int32(segs.count))
            }
            return idtap_track(instrument: track.instrument.rawValue,
                               strings: arena.array(strings),
                               string_count: Int32(strings.count),
                               chikari: track.chikari.map { arena.one(marshal($0)) })
        }
        let pulses = score.meterPulses.map { idtap_meter_pulse(time: $0.time, is_vibhag: $0.isVibhag ? 1 : 0) }
        let tuning = score.tuningTones.map { $0.frequency }

        let cScore = idtap_score(duration: score.duration,
                                 tracks: arena.array(tracks), track_count: Int32(tracks.count),
                                 meter_pulses: arena.array(pulses), meter_pulse_count: Int32(pulses.count),
                                 tuning_hz: arena.array(tuning), tuning_count: Int32(tuning.count))
        let p = arena.one(cScore)
        return withExtendedLifetime(arena) { body(p) }
    }
}
