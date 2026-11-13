// Editing foundation (M4): pure model operations, no UI. Ported from the model-level effects of
// TranscriptionLayer.vue / EditorComponent.vue. Every operation is a mutating method on Piece
// that ends with `settleAfterEdit()`, the same invariant pass the web runs after an edit, so a
// caller can snapshot the Piece value before the call and restore it to undo.

import Foundation

/// Where a trajectory lives: the index into `phraseGrid[track][phraseIdx].trajectoryGrid[stringIdx]`.
public struct TrajectoryLocation: Equatable, Hashable, Sendable {
    public var track: Int
    public var phraseIdx: Int
    public var stringIdx: Int
    public var trajIdx: Int

    public init(track: Int, phraseIdx: Int, stringIdx: Int = 0, trajIdx: Int) {
        self.track = track
        self.phraseIdx = phraseIdx
        self.stringIdx = stringIdx
        self.trajIdx = trajIdx
    }
}

public enum EditError: Error, Equatable, CustomStringConvertible {
    case noSuchTrajectory(TrajectoryLocation)
    case noSuchPhrase(track: Int, phraseIdx: Int)
    case silentTrajectory
    case neighbourAlreadySilent
    case fixedTrajectory
    case noSuchGroup(String)
    case notAdjacent
    case notEditable(String)

    public var description: String {
        switch self {
        case .noSuchTrajectory(let l): return "no trajectory at \(l)"
        case .noSuchPhrase(let t, let p): return "no phrase \(p) on track \(t)"
        case .silentTrajectory: return "Cannot insert silence to a silent trajectory"
        case .neighbourAlreadySilent: return "Neighbouring trajectory is already silent"
        case .fixedTrajectory: return "Cannot insert fixed pitch to a fixed pitch trajectory"
        case .noSuchGroup(let id): return "no group \(id)"
        case .notAdjacent: return "Trajectories are not adjacent"
        case .notEditable(let why): return why
        }
    }
}

public extension Piece {

    // MARK: - Addressing

    func trajectory(at loc: TrajectoryLocation) -> Trajectory? {
        guard phraseGrid.indices.contains(loc.track),
              phraseGrid[loc.track].indices.contains(loc.phraseIdx) else { return nil }
        let grid = phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid
        guard grid.indices.contains(loc.stringIdx), grid[loc.stringIdx].indices.contains(loc.trajIdx) else {
            return nil
        }
        return grid[loc.stringIdx][loc.trajIdx]
    }

    func requireTrajectory(at loc: TrajectoryLocation) throws -> Trajectory {
        guard let t = trajectory(at: loc) else { throw EditError.noSuchTrajectory(loc) }
        return t
    }

    /// Finds a trajectory by uniqueId across every track, phrase and string.
    func location(ofTrajectory uniqueId: String) -> TrajectoryLocation? {
        for t in phraseGrid.indices {
            for p in phraseGrid[t].indices {
                for s in phraseGrid[t][p].trajectoryGrid.indices {
                    if let i = phraseGrid[t][p].trajectoryGrid[s].firstIndex(where: { $0.uniqueId == uniqueId }) {
                        return TrajectoryLocation(track: t, phraseIdx: p, stringIdx: s, trajIdx: i)
                    }
                }
            }
        }
        return nil
    }

    /// The previous trajectory on the same string, crossing phrase boundaries
    /// (`findPreviousTrajectoryOnSameString`).
    func previousLocation(onSameString loc: TrajectoryLocation) -> TrajectoryLocation? {
        if loc.trajIdx > 0 {
            return TrajectoryLocation(track: loc.track, phraseIdx: loc.phraseIdx, stringIdx: loc.stringIdx,
                                      trajIdx: loc.trajIdx - 1)
        }
        var p = loc.phraseIdx - 1
        while p >= 0 {
            let grid = phraseGrid[loc.track][p].trajectoryGrid
            if grid.indices.contains(loc.stringIdx), !grid[loc.stringIdx].isEmpty {
                return TrajectoryLocation(track: loc.track, phraseIdx: p, stringIdx: loc.stringIdx,
                                          trajIdx: grid[loc.stringIdx].count - 1)
            }
            p -= 1
        }
        return nil
    }

    /// The next trajectory on the same string, crossing phrase boundaries
    /// (`findNextTrajectoryOnSameString`).
    func nextLocation(onSameString loc: TrajectoryLocation) -> TrajectoryLocation? {
        let grid = phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid
        if grid.indices.contains(loc.stringIdx), loc.trajIdx < grid[loc.stringIdx].count - 1 {
            return TrajectoryLocation(track: loc.track, phraseIdx: loc.phraseIdx, stringIdx: loc.stringIdx,
                                      trajIdx: loc.trajIdx + 1)
        }
        var p = loc.phraseIdx + 1
        while p < phraseGrid[loc.track].count {
            let g = phraseGrid[loc.track][p].trajectoryGrid
            if g.indices.contains(loc.stringIdx), !g[loc.stringIdx].isEmpty {
                return TrajectoryLocation(track: loc.track, phraseIdx: p, stringIdx: loc.stringIdx, trajIdx: 0)
            }
            p += 1
        }
        return nil
    }

    /// Absolute start of a trajectory: `phrase.startTime + traj.startTime`.
    func absoluteStart(of loc: TrajectoryLocation) -> Double {
        let phrase = phraseGrid[loc.track][loc.phraseIdx]
        return (phrase.startTime ?? 0) + (trajectory(at: loc)?.startTime ?? 0)
    }

    // MARK: - Invariants

    /// What the web runs after an edit, in its order: every touched phrase is `reset()`, the
    /// piece's durations and phrase start times are rebuilt, and the second string is
    /// synchronised. Idempotent, so it is safe to run after every operation.
    mutating func settleAfterEdit(track: Int? = nil) {
        let tracks = track.map { [$0] } ?? Array(phraseGrid.indices)
        for t in tracks where phraseGrid.indices.contains(t) {
            for p in phraseGrid[t].indices {
                // A boundary dragged onto a silence's far end leaves a zero-length silence
                // behind (the web keeps it); nothing can be heard or drawn for it, so drop it.
                for s in phraseGrid[t][p].trajectoryGrid.indices {
                    phraseGrid[t][p].trajectoryGrid[s].removeAll { $0.durTot <= 1e-9 }
                }
                phraseGrid[t][p].repairGroups()
                phraseGrid[t][p].reset()
            }
        }
        durArrayFromPhrases()
        ensureStringSynchronization()
        updateStartTimes()
        // PROP-8: syllables follow their anchor trajectories into whatever phrase now holds
        // them, and the legacy fields are re-projected.
        settleSyllables(track: track)
    }
}

public extension Phrase {
    /// Makes the groups agree with the trajectories after an edit: each group's `num`s are
    /// re-read from where its members now sit, members that are gone are dropped, and a group
    /// left with fewer than two members or with non-contiguous members is removed — the web's
    /// `Group` constructor rejects both, so a document carrying one would not load there.
    /// Trajectories whose `groupId` names no group of the phrase lose it.
    mutating func repairGroups() {
        for s in groupsGrid.indices {
            let trajs = trajectoryGrid.indices.contains(s) ? trajectoryGrid[s] : []
            let index = Dictionary(trajs.enumerated().map { ($1.uniqueId, $0) }, uniquingKeysWith: { a, _ in a })
            var kept: [Group] = []
            for var g in groupsGrid[s] {
                let pairs = g.trajectoryUniqueIds.compactMap { id in index[id].map { ($0, id) } }.sorted { $0.0 < $1.0 }
                g.trajectoryNums = pairs.map(\.0)
                g.trajectoryUniqueIds = pairs.map(\.1)
                if g.trajectoryNums.count >= 2, g.isAdjacent { kept.append(g) }
            }
            groupsGrid[s] = kept
            let ids = Set(kept.map(\.id))
            for i in trajs.indices where trajectoryGrid[s][i].groupId.map({ !ids.contains($0) }) == true {
                trajectoryGrid[s][i].groupId = nil
            }
        }
    }
}

public extension Trajectory {
    /// Takes `dur` off the first segment (`durArray.length === 1` shortens the whole thing).
    mutating func shortenFromStart(by dur: Double) {
        if let da = durArray, da.count > 1 {
            var durs = da.map { $0 * durTot }
            durs[0] -= dur
            durTot -= dur
            durArray = durs.map { $0 / durTot }
        } else {
            durTot -= dur
        }
        updateKrintinArticulationsIfNeeded()
    }

    /// Takes `dur` off the last segment.
    mutating func shortenFromEnd(by dur: Double) {
        if let da = durArray, da.count > 1 {
            var durs = da.map { $0 * durTot }
            durs[durs.count - 1] -= dur
            durTot -= dur
            durArray = durs.map { $0 / durTot }
        } else {
            durTot -= dur
        }
        updateKrintinArticulationsIfNeeded()
    }

    /// The krintin family keeps its hammer/slide articulations keyed by the segment boundaries of
    /// `durArray`; any edit that moves those boundaries must re-key them or a reload will mint a
    /// second set at the new keys. DIVERGENCE (deliberate): the web only does this after a
    /// drag (`updateKrintinArticulations`); here every duration edit does.
    mutating func updateKrintinArticulationsIfNeeded() {
        if (7...11).contains(id) { updateKrintinArticulations() }
    }

    /// TranscriptionLayer.vue:4646 `updateKrintinArticulations`: the articulation that sat at the
    /// old boundary key moves to the new boundary key, in boundary order, skipping the pluck.
    mutating func updateKrintinArticulations() {
        guard let da = durArray else { return }
        let plucked = articulations["0.00"]?.name == "pluck"
        let offset = plucked ? 1 : 0
        let sortedKeys = articulations.keys
            .compactMap { k -> (Double, String)? in (jsNumber(k) ?? Double(k)).map { ($0, k) } }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
        let boundaryCount: Int
        switch id {
        case 7, 11: boundaryCount = 1
        case 8: boundaryCount = 2
        case 9: boundaryCount = 3
        case 10: boundaryCount = 5
        default: return
        }
        var newKeys: [String] = []
        var acc = 0.0
        for i in 0..<boundaryCount where i < da.count {
            acc += da[i]
            newKeys.append(jsNumberString(acc))
        }
        // "wasKeyNew": only boundaries whose key is not already present move.
        var moves: [(from: String, to: String)] = []
        for (i, newKey) in newKeys.enumerated() {
            let oldIdx = offset + i
            guard sortedKeys.indices.contains(oldIdx) else { break }
            if articulations[newKey] == nil { moves.append((sortedKeys[oldIdx], newKey)) }
        }
        var updated = articulations
        for m in moves where m.from != m.to {
            if let a = articulations[m.from] {
                updated[m.to] = a
                updated.removeValue(forKey: m.from)
            }
        }
        articulations = updated
    }
}
