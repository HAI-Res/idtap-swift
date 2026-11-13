// A pre-save check: the invariants Piece.fromJSON and the builders rely on, reported as
// human-readable problems. An empty result means the document will reload as it is.

import Foundation

public extension Piece {

    /// Problems with the piece's internal consistency. Tolerances are the loader's (1e-6 s).
    func validate() -> [String] {
        var out: [String] = []
        let eps = 1e-6

        // Grids line up with the instrumentation.
        if phraseGrid.count != instrumentation.count { out.append("phraseGrid has \(phraseGrid.count) tracks for \(instrumentation.count) instruments") }
        if durArrayGrid.count != phraseGrid.count { out.append("durArrayGrid has \(durArrayGrid.count) tracks for \(phraseGrid.count)") }
        if trackTitles.count != instrumentation.count { out.append("trackTitles has \(trackTitles.count) entries for \(instrumentation.count) instruments") }

        var trajIds: [String: String] = [:]
        var phraseIds = Set<String>()
        var chikariIds = Set<String>()
        for (t, phrases) in phraseGrid.enumerated() {
            let instrument = instrumentation.indices.contains(t) ? instrumentation[t] : .sitar
            var cursor = 0.0
            for (p, phrase) in phrases.enumerated() {
                let label = "track \(t) phrase \(p + 1)"
                if !phraseIds.insert(phrase.uniqueId).inserted { out.append("\(label): duplicate phrase uniqueId \(phrase.uniqueId)") }
                if phrase.pieceIdx != p { out.append("\(label): pieceIdx \(phrase.pieceIdx.map(String.init) ?? "nil") ≠ \(p)") }
                if abs((phrase.startTime ?? -1) - cursor) > eps { out.append("\(label): startTime \(phrase.startTime ?? -1) ≠ \(cursor)") }
                let main = phrase.trajectoryGrid.first ?? []
                let mainSum = main.reduce(0) { $0 + $1.durTot }
                if main.isEmpty { out.append("\(label): no trajectories on the main string") }
                if abs((phrase.durTot ?? -1) - mainSum) > eps { out.append("\(label): durTot \(phrase.durTot ?? -1) ≠ main string \(mainSum)") }
                if let da = phrase.durArray, !main.isEmpty {
                    if da.count != main.count { out.append("\(label): durArray has \(da.count) entries for \(main.count) trajectories") }
                    else if abs(da.reduce(0, +) - 1) > eps { out.append("\(label): durArray sums to \(da.reduce(0, +))") }
                }
                if instrument.isPolyphonic {
                    let second = phrase.trajectoryGrid.count > 1 ? phrase.trajectoryGrid[1] : []
                    if second.isEmpty { out.append("\(label): polyphonic instrument without a second string") }
                    else {
                        let sum = second.reduce(0) { $0 + $1.durTot }
                        if abs(sum - mainSum) > eps { out.append("\(label): second string spans \(sum) s but the phrase is \(mainSum) s") }
                    }
                }
                for (s, trajs) in phrase.trajectoryGrid.enumerated() {
                    var inner = 0.0
                    for (i, traj) in trajs.enumerated() {
                        let tl = "\(label) string \(s + 1) trajectory \(i + 1)"
                        if let prior = trajIds[traj.uniqueId] { out.append("\(tl): duplicate trajectory uniqueId (also \(prior))") }
                        trajIds[traj.uniqueId] = tl
                        if !(traj.durTot > 0) || !traj.durTot.isFinite { out.append("\(tl): durTot \(traj.durTot)") }
                        if traj.num != i { out.append("\(tl): num \(traj.num.map(String.init) ?? "nil") ≠ \(i)") }
                        if traj.phraseIdx != p { out.append("\(tl): phraseIdx \(traj.phraseIdx.map(String.init) ?? "nil") ≠ \(p)") }
                        if abs((traj.startTime ?? -1) - inner) > eps { out.append("\(tl): startTime \(traj.startTime ?? -1) ≠ \(inner)") }
                        inner += traj.durTot
                        if traj.id != 12 {
                            if traj.pitches.isEmpty { out.append("\(tl): sounding trajectory without pitches") }
                            if let da = traj.durArray {
                                if abs(da.reduce(0, +) - 1) > eps { out.append("\(tl): durArray sums to \(da.reduce(0, +))") }
                                // Shapes with a fixed segment count; a multi-bend (6) and a slide (11) vary.
                                if ![6, 11].contains(traj.id), let expected = Piece.segmentCount(forId: traj.id, pitchCount: traj.pitches.count), da.count != expected {
                                    out.append("\(tl): durArray has \(da.count) segments, shape \(traj.id) expects \(expected)")
                                }
                            } else if traj.id != 13 { out.append("\(tl): no durArray") }   // a vibrato has none by design
                            for p in traj.pitches where !p.frequency.isFinite || p.frequency <= 0 { out.append("\(tl): pitch frequency \(p.frequency)") }
                        }
                        for key in traj.articulations.keys where (jsNumber(key) ?? Double(key)) == nil { out.append("\(tl): articulation key '\(key)' is not a number") }
                        if let g = traj.groupId, !(phrase.groupsGrid.flatMap { $0 }.contains { $0.id == g }) { out.append("\(tl): groupId \(g) names no group in the phrase") }
                    }
                }
                let mainIds = Set(main.map(\.uniqueId))
                for (s, groups) in phrase.groupsGrid.enumerated() {
                    for g in groups {
                        let gl = "\(label) group \(g.id) (string \(s + 1))"
                        if g.trajectoryUniqueIds.count < 2 { out.append("\(gl): fewer than 2 members") }
                        if !g.isAdjacent { out.append("\(gl): members are not adjacent (\(g.trajectoryNums))") }
                        for (k, id) in g.trajectoryUniqueIds.enumerated() {
                            guard mainIds.contains(id) else { out.append("\(gl): member \(id) is not on the main string"); continue }
                            if g.trajectoryNums.indices.contains(k), main.indices.contains(g.trajectoryNums[k]), main[g.trajectoryNums[k]].uniqueId != id {
                                out.append("\(gl): member \(k) num \(g.trajectoryNums[k]) does not match its uniqueId")
                            }
                        }
                    }
                }
                for (key, c) in phrase.chikaris {
                    if (jsNumber(key) ?? Double(key)) == nil { out.append("\(label): chikari key '\(key)' is not a number") }
                    if !chikariIds.insert(c.uniqueId).inserted { out.append("\(label): duplicate chikari uniqueId \(c.uniqueId)") }
                }
                cursor += phrase.durTot ?? 0
            }
            if let d = durTot, abs(cursor - d) > eps { out.append("track \(t) spans \(cursor) s but durTot is \(d)") }
            if durArrayGrid.indices.contains(t) {
                let da = durArrayGrid[t]
                if da.count != phrases.count { out.append("track \(t): durArray has \(da.count) entries for \(phrases.count) phrases") }
                else if !phrases.isEmpty, abs(da.reduce(0, +) - 1) > eps { out.append("track \(t): durArray sums to \(da.reduce(0, +))") }
            }
            // Only the first track: the web's legacy sectionStartsGrid named track 0 alone, and on
            // reload its default branch marks every other track's first phrase (as does ours).
            if t == 0, !phrases.isEmpty, phrases[0].isSectionStart != true { out.append("track \(t): the first phrase must start a section") }
            // (section categorisation and ad-hoc lists are not checked against the section count:
            // the loader pads a short list, and the web leaves extra rows, appending more on every
            // save of a multi-track piece — real documents carry both)
        }

        // Meters: sound and non-overlapping.
        var meterIds = Set<String>()
        for (i, m) in meters.enumerated() {
            if !meterIds.insert(m.uniqueId).inserted { out.append("meter \(i): duplicate uniqueId") }
            if m.hierarchy.isEmpty || m.pulseStructures.count != m.hierarchy.count { out.append("meter \(i): \(m.pulseStructures.count) layers for a hierarchy of \(m.hierarchy.count)") }
            if m.repetitions < 1 || m.tempo <= 0 { out.append("meter \(i): repetitions \(m.repetitions), tempo \(m.tempo)") }
            for (j, o) in meters.enumerated() where j > i {
                let aEnd = m.startTime + m.durTot, bEnd = o.startTime + o.durTot
                if m.startTime < bEnd - 0.1 && o.startTime < aEnd - 0.1 { out.append("meters \(i) and \(j) overlap") }
            }
        }

        // Assemblages name real phrases.
        for d in assemblageDescriptors {
            let name = d.string("name") ?? d.string("id") ?? "?"
            let ids = (d.strings("loosePhraseIDs") ?? []) + (d.array("strands") ?? []).flatMap { $0.strings("phraseIDs") ?? [] }
            for id in ids where !phraseIds.contains(id) { out.append("assemblage \(name) names a phrase that does not exist (\(id))") }
        }

        return out
    }

    /// True when `validate()` finds nothing.
    var isValid: Bool { validate().isEmpty }

    /// The syllable tier's invariant codes (PROP-8), errors and warnings, one line per code.
    /// Shown, never blocking a save in 0.3.0: the contract leaves to each client what it does
    /// with an error, and a routine edit on a non-Hindi pack can leave one the user can't fix
    /// without the syllable editor.
    func syllableTierWarnings() -> [String] {
        let v = checkSyllableInvariants()
        return Set((v.errors + v.warnings).map(\.code)).sorted().map { "syllable tier: \($0)" }
    }
}
