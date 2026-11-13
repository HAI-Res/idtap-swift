// Copy / paste (TranscriptionLayer.vue ⌘C :5457, pasteTrajs :7757): the selection is
// remembered with its layout; pasting clones it into a silence that can hold the whole span,
// each clone carved in at the same offset, groups re-created among the clones.

import Foundation

public struct TrajectoryClipboard: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var trajectory: Trajectory
        /// Seconds after the first copied trajectory's start.
        public var offset: Double
        public var groupId: String?
    }
    /// Sorted by offset.
    public var entries: [Entry]
    /// From the first start to the last end.
    public var duration: Double
    public var isEmpty: Bool { entries.isEmpty }
}

public extension Piece {

    /// Remembers the trajectories at `locations` (main string, as the web copies) with their
    /// relative layout.
    func copyTrajectories(at locations: [TrajectoryLocation]) throws -> TrajectoryClipboard {
        var items: [(Trajectory, Double)] = []
        for loc in locations {
            let t = try requireTrajectory(at: loc)
            items.append((t, absoluteStart(of: loc)))
        }
        items.sort { $0.1 < $1.1 }
        guard let first = items.first else { return TrajectoryClipboard(entries: [], duration: 0) }
        let last = items[items.count - 1]
        return TrajectoryClipboard(
            entries: items.map { .init(trajectory: $0.0, offset: $0.1 - first.1, groupId: $0.0.groupId) },
            duration: (last.1 + last.0.durTot) - first.1)
    }

    /// Pastes clones (fresh uniqueIds, groups re-created) so the first one starts at `time`.
    /// The whole span must fall inside one silent trajectory of one phrase; otherwise nothing
    /// changes and an error is thrown. Returns the pasted trajectories' locations in order.
    @discardableResult
    mutating func pasteTrajectories(_ clip: TrajectoryClipboard, track: Int, at time: Double,
                                    stringIdx s: Int = 0) throws -> [TrajectoryLocation] {
        guard !clip.isEmpty else { return [] }
        guard phraseGrid.indices.contains(track) else { throw EditError.noSuchPhrase(track: track, phraseIdx: 0) }
        let eps = 1e-9
        let startPIdx = phraseIdxFromTime(time, track: track)
        let endPIdx = phraseIdxFromTime(time + clip.duration - eps, track: track)
        guard startPIdx >= 0, startPIdx == endPIdx else { throw EditError.notEditable("the paste would cross a phrase division") }
        var phrase = phraseGrid[track][startPIdx]
        guard phrase.trajectoryGrid.indices.contains(s) else { throw EditError.notEditable("no string \(s)") }
        guard let startTIdx = phrase.trajIdxFromTime(time, stringIdx: s),
              let endTIdx = phrase.trajIdxFromTime(time + clip.duration - eps, stringIdx: s),
              startTIdx == endTIdx, phrase.trajectoryGrid[s][startTIdx].id == 12 else {
            throw EditError.notEditable("the paste does not fit inside one silence")
        }
        let phraseStart = phrase.startTime ?? 0
        let instrument = instrumentation[track]
        var pastedIds: [String] = []
        var groupMembers: [String: [String]] = [:]
        var groupOrder: [String] = []

        for entry in clip.entries {
            let newStart = time + entry.offset
            guard let targetTIdx = phrase.trajIdxFromTime(newStart, stringIdx: s) else {
                throw EditError.notEditable("no target at \(newStart)")
            }
            var trajs = phrase.trajectoryGrid[s]
            let target = trajs[targetTIdx]
            guard target.id == 12 else { throw EditError.notEditable("the paste overlaps a sounding trajectory") }
            guard var obj = entry.trajectory.toJSON().objectValue else { continue }
            obj.removeValue(forKey: "uniqueId")
            obj.removeValue(forKey: "groupId")
            var clone = Trajectory.fromJSON(.object(obj), ratios: raga.stratifiedRatios,
                                            fundamental: raga.fundamental, instrument: instrument)
            clone.instrumentation = instrument
            let startingTime = newStart - phraseStart
            let targetStart = target.startTime ?? 0
            let startsTogether = abs(targetStart - startingTime) < eps
            let endsTogether = abs((targetStart + target.durTot) - (startingTime + clone.durTot)) < eps
            if startsTogether && endsTogether {
                trajs[targetTIdx] = clone
            } else if startsTogether {
                trajs[targetTIdx].durTot -= clone.durTot
                trajs.insert(clone, at: targetTIdx)
            } else if endsTogether {
                trajs[targetTIdx].durTot -= clone.durTot
                trajs.insert(clone, at: targetTIdx + 1)
            } else {
                let firstDur = startingTime - targetStart
                let lastDur = target.durTot - firstDur - clone.durTot
                guard lastDur >= -eps else { throw EditError.notEditable("the paste overlaps a sounding trajectory") }
                trajs[targetTIdx].durTot = firstDur
                let tail = Trajectory(id: 12, pitches: [], durTot: max(lastDur, 0), fundID12: raga.fundamental,
                                      instrumentation: instrument)
                trajs.insert(contentsOf: [clone, tail], at: targetTIdx + 1)
            }
            phrase.trajectoryGrid[s] = trajs
            phrase.reset()
            pastedIds.append(clone.uniqueId)
            if let g = entry.groupId {
                if groupMembers[g] == nil { groupOrder.append(g) }
                groupMembers[g, default: []].append(clone.uniqueId)
            }
        }
        phraseGrid[track][startPIdx] = phrase
        // On a phrase that carries the syllable tier, the clones' phonemes become syllables
        // (healed from the legacy fields they were copied with); otherwise the projection
        // would overwrite them on the next settle.
        if s == 0, phrase.syllables != nil, pack != nil, isVocalTrack(track) {
            let pasted = Set(pastedIds)
            let row = phrase.trajectoryGrid[0]
            var runs: [[Trajectory]] = [[]]
            for t in row { if pasted.contains(t.uniqueId) { runs[runs.count - 1].append(t) } else if !runs[runs.count - 1].isEmpty { runs.append([]) } }
            for run in runs where run.contains(where: SyllableTier.hasPhonetics) {
                insertSyllables(SyllableTier.healPhrase(run), track: track, phraseIdx: startPIdx)
            }
        }
        settleAfterEdit(track: track)

        // Groups among the clones (the web builds `new Group` per shared groupId).
        for g in groupOrder {
            let idxs = groupMembers[g]!.compactMap { id in
                phraseGrid[track][startPIdx].trajectoryGrid[s].firstIndex { $0.uniqueId == id }
            }
            if idxs.count >= 2 {
                try? createGroup(track: track, phraseIdx: startPIdx, stringIdx: s, trajIdxs: idxs)
            }
        }
        return pastedIds.compactMap { location(ofTrajectory: $0) }
    }
}
