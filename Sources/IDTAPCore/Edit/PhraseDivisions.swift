// insertNewPhraseDiv (TranscriptionLayer.vue:7108) and deletePhraseDiv (:3155).
//
// Phrase divisions are decided on the main string. A division snaps to a trajectory boundary
// (or a group's boundary) unless it falls inside a silence, which is split at the exact time.
// The second string is then cut at the division: whole trajectories move, a trajectory that
// spans it is split (`handleString2TrajectoryNudging`).

import Foundation

public extension Phrase {

    /// phrase.ts `trajIdxFromTime`: the index (within the string) of the trajectory that
    /// contains absolute `time`, or nil when the time is outside every trajectory.
    func trajIdxFromTime(_ time: Double, stringIdx: Int = 0) -> Int? {
        let phraseTime = time - (startTime ?? 0)
        let trajs = trajectoryGrid.indices.contains(stringIdx) ? trajectoryGrid[stringIdx] : trajectories
        return trajs.firstIndex { traj in
            let st = traj.startTime ?? 0
            return phraseTime >= st - 1e-10 && phraseTime < st + traj.durTot
        }
    }

    /// phrase.ts `consolidateContinuousTrajectories`: silences first, then on the second string
    /// runs of same-pitch fixed trajectories merge into one (stopping at a pluck), keeping the
    /// first one's identity and articulations.
    mutating func consolidateContinuousTrajectories() {
        consolidateSilentTrajs()
        guard trajectoryGrid.count > 1, !trajectoryGrid[1].isEmpty else { return }
        let trajs = trajectoryGrid[1]
        var result: [Trajectory] = []
        var i = 0
        while i < trajs.count {
            let current = trajs[i]
            guard current.id == 0, let firstPitch = current.pitches.first else {
                result.append(current)
                i += 1
                continue
            }
            var j = i + 1
            var total = current.durTot
            while j < trajs.count, trajs[j].id == 0, trajs[j].pitches.count == 1,
                  trajs[j].pitches[0].frequency == firstPitch.frequency,
                  trajs[j].articulations["0.00"]?.name != "pluck" {
                total += trajs[j].durTot
                j += 1
            }
            if j > i + 1 {
                var merged = current
                merged.pitches = [firstPitch]
                merged.durTot = total
                merged.durArray = [1]
                result.append(merged)
            } else {
                result.append(current)
            }
            i = j
        }
        trajectoryGrid[1] = result
        reset()
    }
}

extension Trajectory {
    /// Cuts the trajectory at `ratio` (0…1 of its duration): the receiver keeps the first part,
    /// the returned trajectory is the second. Pitches split at `floor(ratio * (n − 1))` with the
    /// boundary pitch shared; articulations before the cut stay, later ones are re-keyed into
    /// the second part. Ported from `handleString2TrajectoryNudging` (which reads the pitches
    /// before truncating them; the older inline copy in insertNewPhraseDiv did not).
    mutating func split(atRatio ratio: Double, firstDuration: Double, secondDuration: Double) -> Trajectory {
        let original = pitches
        if original.isEmpty {
            // A silence: nothing to share but the duration.
            durTot = firstDuration
            durArray = nil
            return Trajectory(id: id, pitches: [], durTot: secondDuration, fundID12: fundID12,
                              instrumentation: instrumentation)
        }
        let splitIdx = Int(floor(ratio * Double(max(original.count - 1, 0))))
        var firstArts: [String: Articulation] = [:]
        var secondArts: [String: Articulation] = [:]
        for (key, art) in articulations {
            guard let t = jsNumber(key) ?? Double(key) else { continue }
            if t <= ratio {
                firstArts[key] = art
            } else {
                let newRatio = (t - ratio) / (1 - ratio)
                secondArts[String(format: "%.2f", newRatio)] = art
            }
        }
        pitches = Array(original[0...min(splitIdx, original.count - 1)])
        durTot = firstDuration
        articulations = firstArts
        durArray = nil
        // Re-derive the shape defaults for the shortened first part.
        self = Trajectory(id: id, pitches: pitches, durTot: durTot, slope: slope,
                          articulations: firstArts, fundID12: fundID12, vibObj: vibObj,
                          instrumentation: instrumentation, vowel: vowel, vowelIpa: vowelIpa,
                          vowelHindi: vowelHindi, vowelEngTrans: vowelEngTrans,
                          groupId: groupId, automation: automation, uniqueId: uniqueId, extra: extra)
        return Trajectory(id: id, pitches: Array(original[min(splitIdx, original.count - 1)...]),
                          durTot: secondDuration, articulations: secondArts,
                          instrumentation: instrumentation, automation: automation)
    }
}

public extension Piece {

    /// Where `insertPhraseDivision` would put a division asked for at `time` on `track`, without
    /// making it (the editor's guide line shows this before the click). Nil when there is no
    /// phrase there or nothing to divide.
    func phraseDivisionTime(track: Int, at time: Double) -> Double? {
        guard phraseGrid.indices.contains(track) else { return nil }
        let pIdx = phraseIdxFromTime(time, track: track)
        guard phraseGrid[track].indices.contains(pIdx) else { return nil }
        let (snapped, inSilence) = divisionSnap(phrase: phraseGrid[track][pIdx], at: time)
        if inSilence { return snapped }
        let divs = possibleDivisions(track: track)
        return divs.min { abs($0.time - snapped) < abs($1.time - snapped) }?.time
    }

    /// The first snapping step: inside a group → the group's nearer end; inside a sounding
    /// trajectory → its nearer end; inside a silence the time stays (and `inSilence` is true).
    private func divisionSnap(phrase: Phrase, at requestedTime: Double) -> (time: Double, inSilence: Bool) {
        var time = requestedTime
        let phraseStart = phrase.startTime ?? 0
        let tIdx = phrase.trajIdxFromTime(time, stringIdx: 0)
        let traj = tIdx.map { phrase.trajectories[$0] }
        if let traj, let gid = traj.groupId, let group = phrase.getGroupFromId(gid),
           let firstNum = group.trajectoryNums.min(), let lastNum = group.trajectoryNums.max(),
           phrase.trajectories.indices.contains(firstNum), phrase.trajectories.indices.contains(lastNum) {
            let start = phraseStart + (phrase.trajectories[firstNum].startTime ?? 0)
            let end = phraseStart + (phrase.trajectories[lastNum].startTime ?? 0) + phrase.trajectories[lastNum].durTot
            time = (end - time <= time - start) ? end : start
        } else if let traj, traj.id != 12 {
            let start = phraseStart + (traj.startTime ?? 0)
            let end = start + traj.durTot
            time = abs(end - time) <= abs(time - start) ? end : start
        }
        return (time, traj?.id == 12)
    }

    /// Every trajectory boundary on the track (possibleTrajDivs): (time, phrase, trajectory before it).
    private func possibleDivisions(track: Int) -> [(time: Double, phraseIdx: Int, trajIdx: Int)] {
        var divs: [(time: Double, phraseIdx: Int, trajIdx: Int)] = []
        for (p, ph) in phraseGrid[track].enumerated() {
            let st = ph.startTime ?? 0
            for (i, t) in ph.trajectories.enumerated() where i > 0 {
                divs.append((st + (t.startTime ?? 0), p, i - 1))
            }
        }
        return divs.filter { $0.time.isFinite }
    }

    /// Divides phrase `phraseIdx` of `track` at `time` (absolute seconds), returning the new
    /// phrase's uniqueId. Snapping (all on the main string): inside a group → the group's nearer
    /// end; inside a sounding trajectory → its nearer end; inside a silence → the exact time,
    /// splitting the silence on both strings. When nothing sounds at all the division is at the
    /// click time. The new phrase is never a section start.
    @discardableResult
    mutating func insertPhraseDivision(track: Int, phraseIdx: Int, at requestedTime: Double) throws -> String {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        let phrase = phraseGrid[track][phraseIdx]
        let (time, inSilence) = divisionSnap(phrase: phrase, at: requestedTime)
        if inSilence {
            return splitSilence(track: track, phraseIdx: phraseIdx, at: time)
        }

        // Snap to the closest trajectory boundary on the whole track (possibleTrajDivs).
        let divs = possibleDivisions(track: track)
        guard !divs.isEmpty else {
            var newPhrase = Phrase(trajectories: [], raga: phrase.raga ?? raga,
                                   instrumentation: instrumentation.map(\.rawValue))
            if phrase.syllables != nil { newPhrase.syllables = [] }
            phraseGrid[track].insert(newPhrase, at: phraseIdx + 1)
            settleAfterEdit(track: track)
            return newPhrase.uniqueId
        }
        var best = divs[0]
        for d in divs where abs(d.time - time) < abs(best.time - time) { best = d }
        let finalTime = best.time
        let pIdx = best.phraseIdx
        let cutAfter = best.trajIdx

        var phraseA = phraseGrid[track][pIdx]
        let moved = Array(phraseA.trajectories[(cutAfter + 1)...])
        let movedGroups = Piece.partitionGroups(&phraseA, stringIdx: 0, firstMovedNum: cutAfter + 1)
        phraseA.trajectories.removeSubrange((cutAfter + 1)...)
        phraseA.durTotFromTrajectories()
        phraseA.durArrayFromTrajectories()
        let movedChikaris = Piece.splitChikaris(&phraseA.chikariGrid, at: phraseA.durTot ?? 0)
        var phraseB = Phrase(trajectories: moved, chikaris: movedChikaris, raga: phraseA.raga ?? raga,
                             instrumentation: instrumentation.map(\.rawValue))
        phraseB.groupsGrid[0] = movedGroups
        phraseB.isSectionStart = false
        // The new phrase carries the tier if the one it came from did; settling re-homes the
        // moved trajectories' syllables into it (PROP-8 re-homing).
        if phraseA.syllables != nil { phraseB.syllables = [] }
        phraseB.startTime = finalTime
        phraseA.startTime = phraseGrid[track][pIdx].startTime
        phraseGrid[track][pIdx] = phraseA
        phraseGrid[track].insert(phraseB, at: pIdx + 1)
        if phraseGrid[track][pIdx].trajectoryGrid.count > 1, !phraseGrid[track][pIdx].trajectoryGrid[1].isEmpty {
            nudgeSecondString(track: track, previous: pIdx, current: pIdx + 1, divisionTime: finalTime)
        }
        settleAfterEdit(track: track)
        return phraseB.uniqueId
    }

    /// Splits the silence containing `time` on both strings, then divides the phrase at `time`.
    private mutating func splitSilence(track: Int, phraseIdx: Int, at time: Double) -> String {
        var phrase = phraseGrid[track][phraseIdx]
        let phraseStart = phrase.startTime ?? 0
        for s in 0..<min(2, phrase.trajectoryGrid.count) where !phrase.trajectoryGrid[s].isEmpty {
            guard let i = phrase.trajIdxFromTime(time, stringIdx: s), phrase.trajectoryGrid[s][i].id == 12 else { continue }
            let current = phrase.trajectoryGrid[s][i]
            let first = time - (phraseStart + (current.startTime ?? 0))
            let second = current.durTot - first
            guard first > 0.001, second > 0.001 else { continue }
            phrase.trajectoryGrid[s][i].durTot = first
            let tail = Trajectory(id: 12, pitches: [], durTot: second, fundID12: raga.fundamental,
                                  instrumentation: instrumentation[track])
            phrase.trajectoryGrid[s].insert(tail, at: i + 1)
            phrase.reset()
        }
        phrase.startTime = phraseStart
        guard let splitIndex = phrase.trajectories.firstIndex(where: { phraseStart + ($0.startTime ?? 0) >= time - 1e-9 }) else {
            phraseGrid[track][phraseIdx] = phrase
            settleAfterEdit(track: track)
            return phrase.uniqueId
        }
        let moved = Array(phrase.trajectories[splitIndex...])
        let movedGroups = Piece.partitionGroups(&phrase, stringIdx: 0, firstMovedNum: splitIndex)
        phrase.trajectories.removeSubrange(splitIndex...)
        let movedChikaris = Piece.splitChikaris(&phrase.chikariGrid, at: time - phraseStart)
        var newPhrase = Phrase(trajectories: moved, chikaris: movedChikaris, raga: phrase.raga ?? raga,
                               instrumentation: instrumentation.map(\.rawValue),
                               categorizationGrid: phrase.categorizationGrid,
                               adHocCategorizationGrid: phrase.adHocCategorizationGrid)
        newPhrase.groupsGrid[0] = movedGroups
        newPhrase.isSectionStart = false
        if phrase.syllables != nil { newPhrase.syllables = [] }
        newPhrase.startTime = time
        phraseGrid[track][phraseIdx] = phrase
        phraseGrid[track].insert(newPhrase, at: phraseIdx + 1)
        if phrase.trajectoryGrid.count > 1, !phrase.trajectoryGrid[1].isEmpty {
            nudgeSecondString(track: track, previous: phraseIdx, current: phraseIdx + 1, divisionTime: time)
        }
        settleAfterEdit(track: track)
        return newPhrase.uniqueId
    }

    /// Splits a phrase's groups on `stringIdx` around a division before trajectory
    /// `firstMovedNum`: groups wholly before it stay, groups wholly after it are returned with
    /// their `num`s re-based for the new phrase, and a group the division cuts through is
    /// dissolved (its members lose their `groupId`). DIVERGENCE (deliberate): the web keeps the
    /// group with members now in another phrase, which its loader rejects on the next open.
    static func partitionGroups(_ phrase: inout Phrase, stringIdx s: Int, firstMovedNum: Int) -> [Group] {
        guard phrase.groupsGrid.indices.contains(s) else { return [] }
        var kept: [Group] = []
        var moved: [Group] = []
        for var g in phrase.groupsGrid[s] {
            let before = g.trajectoryNums.filter { $0 < firstMovedNum }
            if before.count == g.trajectoryNums.count {
                kept.append(g)
            } else if before.isEmpty {
                g.trajectoryNums = g.trajectoryNums.map { $0 - firstMovedNum }
                moved.append(g)
            } else {
                for i in phrase.trajectoryGrid[s].indices where phrase.trajectoryGrid[s][i].groupId == g.id {
                    phrase.trajectoryGrid[s][i].groupId = nil
                }
            }
        }
        phrase.groupsGrid[s] = kept
        return moved
    }

    /// Moves the chikaris at or after `cut` (phrase-relative seconds) out of `grid[0]`, re-keyed
    /// relative to the cut and rounded to 10 ms as the web does.
    static func splitChikaris(_ grid: inout [[String: Chikari]], at cut: Double) -> [String: Chikari] {
        guard !grid.isEmpty else { return [:] }
        var moved: [String: Chikari] = [:]
        for (key, c) in grid[0] {
            guard let t = jsNumber(key) ?? Double(key), t >= cut else { continue }
            moved[jsNumberString((100 * (t - cut)).rounded() / 100)] = c
            grid[0].removeValue(forKey: key)
        }
        return moved
    }

    /// `handleString2TrajectoryNudging`: redistributes the two phrases' second-string
    /// trajectories around `divisionTime`, splitting the one that spans it.
    private mutating func nudgeSecondString(track: Int, previous: Int, current: Int, divisionTime: Double) {
        let eps = 1e-9
        while phraseGrid[track][previous].trajectoryGrid.count < 2 { phraseGrid[track][previous].trajectoryGrid.append([]) }
        while phraseGrid[track][current].trajectoryGrid.count < 2 { phraseGrid[track][current].trajectoryGrid.append([]) }
        struct Rec { var traj: Trajectory; var absStart: Double; var absEnd: Double }
        var combined: [Rec] = []
        for (p, ph) in [(previous, phraseGrid[track][previous]), (current, phraseGrid[track][current])] {
            _ = p
            let st = ph.startTime ?? 0
            for t in ph.trajectoryGrid[1] {
                let s = st + (t.startTime ?? 0)
                combined.append(Rec(traj: t, absStart: s, absEnd: s + t.durTot))
            }
        }
        var toPrev: [(Trajectory, Double)] = []
        var toCurr: [(Trajectory, Double)] = []
        for rec in combined {
            if rec.absEnd <= divisionTime + eps { toPrev.append((rec.traj, rec.absStart)); continue }
            if rec.absStart >= divisionTime - eps { toCurr.append((rec.traj, rec.absStart)); continue }
            let firstDur = max(0, divisionTime - rec.absStart)
            let secondDur = max(0, rec.absEnd - divisionTime)
            // DIVERGENCE (deliberate): the web moves the whole trajectory to one side when the
            // other part is 1 ms or less, leaving the two strings of a phrase unequal; here the
            // split is exact so the strings always sum alike (a sub-ms sliver is the price).
            if firstDur <= eps { toCurr.append((rec.traj, rec.absStart)); continue }
            if secondDur <= eps { toPrev.append((rec.traj, rec.absStart)); continue }
            var head = rec.traj
            let tail = head.split(atRatio: firstDur / (firstDur + secondDur),
                                  firstDuration: firstDur, secondDuration: secondDur)
            toPrev.append((head, rec.absStart))
            toCurr.append((tail, divisionTime))
        }
        toPrev.sort { $0.1 < $1.1 }
        toCurr.sort { $0.1 < $1.1 }
        phraseGrid[track][previous].trajectoryGrid[1] = toPrev.map(\.0)
        phraseGrid[track][current].trajectoryGrid[1] = toCurr.map(\.0)
    }

    /// Merges phrase `phraseIdx` (which must not be the first) into the one before it: chikaris
    /// re-keyed by the previous phrase's duration, trajectories appended per string, the
    /// previous phrase's categorisation kept, ad-hoc categories unioned, section metadata for
    /// the removed phrase dropped, then `consolidateContinuousTrajectories`.
    mutating func deletePhraseDivision(track: Int, phraseIdx: Int) throws {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        guard phraseIdx > 0 else { throw EditError.notEditable("the first phrase has no division before it") }
        let phrase = phraseGrid[track][phraseIdx]
        var prev = phraseGrid[track][phraseIdx - 1]
        let prevDur = prev.durTot ?? 0
        let effective = effectiveSyllables(track: track)
        for (key, c) in phrase.chikaris {
            guard let t = jsNumber(key) ?? Double(key) else { continue }
            prev.chikaris[String(format: "%.2f", prevDur + t)] = c
        }
        // The absorbed phrase's groups come along (the web drops them and leaves the members'
        // groupIds dangling); their nums are re-based when the piece settles.
        for s in phrase.groupsGrid.indices where !phrase.groupsGrid[s].isEmpty {
            while prev.groupsGrid.count <= s { prev.groupsGrid.append([]) }
            let offset = prev.trajectoryGrid.indices.contains(s) ? prev.trajectoryGrid[s].count : 0
            for var g in phrase.groupsGrid[s] {
                g.trajectoryNums = g.trajectoryNums.map { $0 + offset }
                prev.groupsGrid[s].append(g)
            }
        }
        if instrumentation[track].isPolyphonic {
            for s in 0..<2 where phrase.trajectoryGrid.indices.contains(s) && !phrase.trajectoryGrid[s].isEmpty {
                while prev.trajectoryGrid.count <= s { prev.trajectoryGrid.append([]) }
                prev.trajectoryGrid[s].append(contentsOf: phrase.trajectoryGrid[s])
            }
        } else {
            prev.trajectories.append(contentsOf: phrase.trajectories)
        }
        // The removed phrase's syllables are pooled into the one that absorbs its trajectories
        // (PROP-8: a merge deletes a phrase and its list, so they must not be lost with it).
        // When only one of the two carries the tier, the other's text is kept by taking its
        // in-memory heal along: otherwise its trajectories, now in a phrase that is projected,
        // would lose their vowels and consonants. A phrase holding an unreadable `syllables`
        // value is left alone.
        if (prev.syllables != nil || phrase.syllables != nil), !prev.hasUnreadableSyllables {
            prev.syllables = (prev.syllables ?? effective[phraseIdx - 1])
                + (phrase.hasUnreadableSyllables ? [] : (phrase.syllables ?? effective[phraseIdx]))
        }
        for cat in phrase.adHocCategorizationGrid where !prev.adHocCategorizationGrid.contains(cat) {
            prev.adHocCategorizationGrid.append(cat)
        }
        prev.consolidateContinuousTrajectories()
        if phrase.isSectionStart == true {
            let starts = sectionStartsGridComputed[track]
            if let sectionIdx = starts.firstIndex(of: phraseIdx) {
                if sectionCatGrid.indices.contains(track), sectionCatGrid[track].indices.contains(sectionIdx) {
                    sectionCatGrid[track].remove(at: sectionIdx)
                }
                if adHocSectionCatGrid.indices.contains(track), adHocSectionCatGrid[track].indices.contains(sectionIdx) {
                    adHocSectionCatGrid[track].remove(at: sectionIdx)
                }
            }
        }
        phraseGrid[track][phraseIdx - 1] = prev
        phraseGrid[track].remove(at: phraseIdx)
        settleAfterEdit(track: track)
    }
}

// MARK: - nudgePhraseDiv (TranscriptionLayer.vue:5805)

public extension Piece {

    /// Moves the division that starts phrase `phraseIdx` by one trajectory: `+1` past the
    /// phrase's first trajectory, `-1` before the previous phrase's last one. Implemented as the
    /// web does it — delete the division, re-insert it at the new boundary — while carrying the
    /// phrase's categorisation, ad-hoc categories and section status (with its categorisation)
    /// across. Does nothing when the move would empty a phrase.
    mutating func nudgePhraseDivision(track: Int, phraseIdx: Int, by amount: Int) throws {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        guard phraseIdx > 0 else { throw EditError.notEditable("the first phrase has no division before it") }
        guard amount == 1 || amount == -1 else { throw EditError.notEditable("nudge by ±1") }
        let phrase = phraseGrid[track][phraseIdx]
        let prev = phraseGrid[track][phraseIdx - 1]
        let newDivisionTime: Double
        if amount == 1 {
            guard phrase.trajectories.count >= 2 else { return }
            newDivisionTime = (phrase.startTime ?? 0) + phrase.trajectories[0].durTot
        } else {
            guard prev.trajectories.count > 1 else { return }
            let keep = prev.trajectories.dropLast().reduce(0) { $0 + $1.durTot }
            newDivisionTime = (prev.startTime ?? 0) + keep
        }
        let wasSection = phrase.isSectionStart == true
        var sectionCat: JSONValue? = nil
        var adHocSectionCat: [String]? = nil
        if wasSection, let sIdx = sectionStartsGridComputed[track].firstIndex(of: phraseIdx) {
            if sectionCatGrid.indices.contains(track), sectionCatGrid[track].indices.contains(sIdx) {
                sectionCat = sectionCatGrid[track][sIdx]
            }
            if adHocSectionCatGrid.indices.contains(track), adHocSectionCatGrid[track].indices.contains(sIdx) {
                adHocSectionCat = adHocSectionCatGrid[track][sIdx]
            }
        }
        let categorization = phrase.categorizationGrid
        let adHoc = phrase.adHocCategorizationGrid

        try deletePhraseDivision(track: track, phraseIdx: phraseIdx)
        try insertPhraseDivision(track: track, phraseIdx: phraseIdx - 1, at: newDivisionTime)
        guard phraseGrid[track].indices.contains(phraseIdx) else { return }
        phraseGrid[track][phraseIdx].categorizationGrid = categorization
        phraseGrid[track][phraseIdx].adHocCategorizationGrid = adHoc
        phraseGrid[track][phraseIdx - 1].consolidateContinuousTrajectories()
        if wasSection {
            phraseGrid[track][phraseIdx].isSectionStart = true
            if let sIdx = sectionStartsGridComputed[track].firstIndex(of: phraseIdx) {
                while sectionCatGrid.count <= track { sectionCatGrid.append([]) }
                while adHocSectionCatGrid.count <= track { adHocSectionCatGrid.append([]) }
                sectionCatGrid[track].insert(sectionCat ?? Piece.initSecCategorization(), at: min(sIdx, sectionCatGrid[track].count))
                adHocSectionCatGrid[track].insert(adHocSectionCat ?? [], at: min(sIdx, adHocSectionCatGrid[track].count))
            }
        }
        settleAfterEdit(track: track)
    }
}
