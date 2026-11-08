// A new, empty transcription: one phrase of silence as long as the recording (or the length
// asked for), ready to draw into.

import Foundation

public extension Piece {

    /// An empty transcription of `duration` seconds for one instrument: a single phrase holding
    /// a single silence, so drawing anywhere inside it works as in any piece. The raga carries
    /// its name and Sa; its rules are the default (Yaman's) until the real ones load by name.
    static func newTranscription(title: String, ragaName: String, fundamental: Double,
                                 instrument: Instrument, duration: Double) -> Piece {
        let dur = max(duration, 1)
        let raga = Raga(name: ragaName, fundamental: fundamental)
        let silence = Trajectory(id: 12, pitches: [], durTot: dur, fundID12: fundamental,
                                 instrumentation: instrument)
        var phrase = Phrase(trajectories: [silence], durTot: dur, raga: raga, startTime: 0,
                            instrumentation: [instrument.rawValue])
        if instrument.isPolyphonic {
            // Both strings start silent.
            let second = Trajectory(id: 12, pitches: [], durTot: dur, fundID12: fundamental, instrumentation: instrument)
            phrase.trajectoryGrid = [[silence], [second]]
        }
        var piece = Piece(phrases: [phrase], durTot: dur, raga: raga, title: title,
                          instrumentation: [instrument], phraseGrid: [[phrase]])
        piece.settleAfterEdit()
        return piece
    }

    /// Lengthen the piece to `duration` seconds (for a recording longer than the transcription)
    /// by extending, or adding, a silence at the end of every track. Never shortens.
    mutating func extend(toDuration duration: Double) {
        for t in phraseGrid.indices {
            guard let p = phraseGrid[t].indices.last else { continue }
            let phraseEnd = (phraseGrid[t][p].startTime ?? 0) + (phraseGrid[t][p].durTot ?? 0)
            let extra = duration - phraseEnd
            guard extra > 1e-6 else { continue }
            for s in phraseGrid[t][p].trajectoryGrid.indices {
                if let last = phraseGrid[t][p].trajectoryGrid[s].indices.last, phraseGrid[t][p].trajectoryGrid[s][last].id == 12 {
                    phraseGrid[t][p].trajectoryGrid[s][last].durTot += extra
                } else {
                    let inst = instrumentation.indices.contains(t) ? instrumentation[t] : .sitar
                    phraseGrid[t][p].trajectoryGrid[s].append(Trajectory(id: 12, pitches: [], durTot: extra,
                                                                         fundID12: raga.fundamental, instrumentation: inst))
                }
            }
            phraseGrid[t][p].durTot = (phraseGrid[t][p].durTot ?? 0) + extra
        }
        settleAfterEdit()
        durTot = max(durTot ?? 0, duration)
    }
}
