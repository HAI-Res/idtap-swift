// VocalTrackBuilder — a vocal track of a Piece as IDTAP's Klatt voice takes it (IDTAPScore.VocalPart).
//
// A port of the Python client's `idtap/synthesis/voice.py` `track_spec` (and `control.py`
// `extract_track_control` at 100 Hz), which the web app ports too (`src/ts/klatt/vocalTrack.ts`), so the
// three apps hand the voice the same track: f0 and gain every 10 ms; one span per sounding trajectory with
// its legacy vowel and consonant IPA and, from the syllable tier, the syllable's pack keys and timing.
// The vowel formants, consonant gestures and measured recipes that used to live here (SungSyllables)
// are the voice's front end now (idtap-klatt `src/sing`).

import Foundation
import IDTAPScore

public enum VocalTrackBuilder {

    /// The time a trajectory takes up in the track: its duration, or nothing when that is not a positive
    /// finite number (a damaged file). Such a trajectory is not sung and does not move the ones after it.
    static func length(_ traj: Trajectory) -> Double {
        traj.durTot.isFinite && traj.durTot > 0 ? traj.durTot : 0
    }

    /// trajectory uniqueId → the syllable it is sung in. A syllable runs from its anchor to the next
    /// anchor or a silence, across phrase boundaries (the contract's span rule).
    static func tier(_ piece: Piece, track t: Int) -> [String: VocalSyllable] {
        guard piece.phraseGrid.indices.contains(t), piece.isVocalTrack(t),
              let pack = PhonemePack.named(TranscriptionSystem.phonology(piece.system)) else { return [:] }
        let trajs = piece.allTrajectories(track: t, stringIdx: 0)
        var startOf: [String: Double] = [:], durOf: [String: Double] = [:]
        var start = 0.0
        for traj in trajs {
            startOf[traj.uniqueId] = start
            durOf[traj.uniqueId] = length(traj)
            start += length(traj)
        }
        var out: [String: VocalSyllable] = [:]
        let spans = piece.syllableSpans(track: t, syllables: piece.effectiveSyllables(track: t)).spans
        for span in spans {
            let uids = span.trajs.map { piece.phraseGrid[t][$0.p].trajectoryGrid[0][$0.i].uniqueId }
            guard let first = uids.first, let s0 = startOf[first] else { continue }
            let syl = span.syllable
            let base = VocalSyllable(start: s0, duration: uids.reduce(0) { $0 + (durOf[$1] ?? 0) }, pack: pack.id,
                                     onset: syl.onset?.keys, nucleus: syl.nucleus, coda: syl.coda?.keys,
                                     lyricVowel: syl.lyricVowel)
            for (i, u) in uids.enumerated() {
                var s = base
                s.first = i == 0
                s.last = i == uids.count - 1
                out[u] = s
            }
        }
        return out
    }

    public static func build(_ piece: Piece, track t: Int) -> VocalPart {
        let trajs = piece.phraseGrid.indices.contains(t) ? piece.allTrajectories(track: t, stringIdx: 0) : []
        var starts: [Double] = []
        var at = 0.0
        for traj in trajs { starts.append(at); at += length(traj) }
        var durTot = piece.durTot.flatMap { $0.isFinite ? $0 : nil } ?? 0
        durTot = max(durTot, at)
        let n = VocalPart.frameCount(duration: durTot)
        var f0 = [Double](repeating: 0, count: n), gain = [Double](repeating: 0, count: n)
        let tier = tier(piece, track: t)
        var spans: [VocalSpan] = []
        for (i, traj) in trajs.enumerated() where traj.id != 12 && length(traj) > 0 {
            let start = starts[i], end = start + traj.durTot
            var span = VocalSpan(start: start, end: end)
            if let v = traj.vowel, !v.isEmpty { span.vowel = v }
            if let c = traj.startConsonantIpa, !c.isEmpty { span.onset = c }
            if let c = traj.endConsonantIpa, !c.isEmpty { span.coda = c }
            span.syllable = tier[traj.uniqueId]
            spans.append(span)
            guard let range = VocalPart.frames(start: start, end: end, count: n) else { continue }
            for k in range {
                let x = min(max((Double(k) * (1 / VocalPart.frameRate) - start) / traj.durTot, 0), 1)
                f0[k] = VocalPart.finite(traj.compute(x))
                gain[k] = VocalPart.finite(traj.automation?.valueAtX(x) ?? 1)
            }
        }
        var part = VocalPart(f0: f0, gain: gain, spans: spans,
                             female: piece.instrumentation.indices.contains(t) && piece.instrumentation[t] == .vocalF, seed: max(t, 0))
        // formants drawn by hand (FormantEditing), per frame
        let ft = piece.formantTrack(t)
        if ft.lanes.contains(where: { $0.trajectories.contains { !$0.isSilent } }) {
            part.formants = ft.lanes.map { $0.frames(count: n) }
        }
        if ft.consonant.contains(where: { $0.trajectories.contains { !$0.isSilent } }) {
            part.consonants = ft.consonant.enumerated().map { c, l in
                l.frames(count: n).map { $0 > 0 ? FormantTrack.value(fromInternal: $0, consonant: c) : -1 }
            }
        }
        if !ft.events.isEmpty { part.events = ft.events }
        return part
    }
}
