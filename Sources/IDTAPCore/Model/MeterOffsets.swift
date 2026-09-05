// Pulse offsetting: meter.ts offsetPulse / _offsetPulseDirect / offsetSegmentBoundary /
// replaceAllChildrenPulseStructures, and resetTempo (generalised over the layer count; the
// reference spells the same steps out for one to four layers).

import Foundation

public extension Meter {

    /// Drags a pulse by `offset` seconds. A vibhag boundary re-spaces both neighbouring
    /// segments evenly (`offsetSegmentBoundary`); any other pulse moves within its structure
    /// (refusing more than half a pulse unless `override`) and its children are rebuilt.
    mutating func offsetPulse(_ pulseId: String, by offset: Double, override: Bool = false) throws {
        if try offsetSegmentBoundary(pulseId, offset) { return }
        try offsetPulseDirect(pulseId, offset, override: override)
    }

    mutating func offsetPulseDirect(_ pulseId: String, _ offset: Double, override: Bool = false) throws {
        guard let pulse = findAnyCopy(of: pulseId), let layer = pulse.lowestLayer,
              let psID = pulse.affiliations.first(where: { $0.layer == layer })?.psId,
              let (psLayer, psIdx) = pulseStructureIndex(id: psID) else {
            throw MeterError.message("Pulse \(pulseId) not found")
        }
        var ps = pulseStructures[psLayer][psIdx]
        let first = pulse.affiliations.first?.idx == 0
        if layer == 0 && psIdx > 0 && ps.segmentedMeterIdx == 0 && first {
            // The previous structure absorbs the change in its total duration.
            var prev = pulseStructures[0][psIdx - 1]
            let newDurTot = prev.durTot + offset
            let newPulseDur = newDurTot / Double(prev.size)
            let newLinear = prev.pulses.enumerated().map { i, p in (p.realTime - prev.startTime) - newPulseDur * Double(i) }
            prev.tempo = 60 / newPulseDur
            prev.pulseDur = 60 / prev.tempo
            prev.linearOffsets = newLinear
            prev.proportionalOffsets = newLinear.map { $0 / prev.pulseDur }
            pulseStructures[0][psIdx - 1] = prev
        }
        guard let pulseIdx = ps.getPulseIdxFromId(pulseId) else { throw MeterError.message("Pulse not in its structure") }
        var newOffsets = ps.linearOffsets
        while newOffsets.count < ps.size { newOffsets.append(0) }
        newOffsets[pulseIdx] += offset
        try ps.adjustLinearOffsets(newOffsets, override: override)
        store(ps, at: psLayer, psIdx)
        try replaceAllChildrenPulseStructures(pulseId, layer: layer + 1)
    }

    /// Rebuilds every structure below `layer` that hangs from this pulse or the one before it,
    /// so subdivisions follow a moved parent.
    mutating func replaceAllChildrenPulseStructures(_ pulseId: String, layer: Int) throws {
        guard layer < pulseStructures.count else { return }
        let bottom = allPulses.filter { ($0.lowestLayer ?? Int.max) <= layer - 1 }
        guard let pulseIdx = bottom.firstIndex(where: { $0.uniqueId == pulseId }) else {
            throw MeterError.message("Pulse \(pulseId) not found")
        }
        guard pulseIdx > 0 else { throw MeterError.message("Cannot shift first pulse") }
        let prevPulse = bottom[pulseIdx - 1]
        var parentIds = [prevPulse.uniqueId, pulseId]
        var removeGrid: [[Int]] = []
        for i in layer..<pulseStructures.count {
            var removeIdxs: [Int] = []
            for (j, ps) in pulseStructures[i].enumerated() where ps.parentPulseID.map({ parentIds.contains($0) }) == true {
                removeIdxs.append(j)
                for p in ps.pulses where !parentIds.contains(p.uniqueId) { parentIds.append(p.uniqueId) }
            }
            removeGrid.append(removeIdxs)
        }
        for (i, removeIdxs) in removeGrid.enumerated() {
            guard !removeIdxs.isEmpty else { continue }
            let relLayer = i + layer
            let lps = pulseStructures[relLayer - 1].flatMap(\.pulses)
            var layerDurs = (0..<(lps.count - 1)).map { lps[$0 + 1].realTime - lps[$0].realTime }
            let durTot = Double(repetitions) * cycleDur
            layerDurs.append(durTot - lps[lps.count - 1].realTime + lps[0].realTime)
            var replacePSs: [PulseStructure] = []
            switch hierarchy[relLayer] {
            case .count:
                for idx in removeIdxs {
                    let old = pulseStructures[relLayer][idx]
                    replacePSs.append(makeChildStructure(parentId: lps[idx].uniqueId, duration: layerDurs[idx],
                                                         size: old.size, layer: relLayer))
                }
            case .segments(let h):
                let summed = h.reduce(0, +)
                guard let prevAff = prevPulse.affiliations.first(where: { $0.layer == relLayer - 1 }) else {
                    throw MeterError.message("Pulse \(prevPulse.uniqueId) does not have affiliation in layer \(relLayer - 1)")
                }
                let startIdx: Int
                if prevAff.segmentedMeterIdx == 0 {
                    startIdx = prevAff.idx
                } else {
                    guard let upper = hierarchy[relLayer - 1].segmentsOrNil else {
                        throw MeterError.message("Cannot have segmented meter index for layer \(relLayer - 1) because it is not a hierarchical layer")
                    }
                    startIdx = prevAff.idx + upper.prefix(prevAff.segmentedMeterIdx).reduce(0, +)
                }
                for (j, dur) in layerDurs.enumerated() where j >= startIdx && j < startIdx + 2 {
                    let unitDur = dur / Double(summed)
                    for (k, subH) in h.enumerated() {
                        let d = unitDur * Double(subH)
                        if k == 0 {
                            replacePSs.append(makeChildStructure(parentId: lps[j].uniqueId, duration: d, size: subH, layer: relLayer))
                        } else {
                            let st = lps[j].realTime + unitDur * Double(h.prefix(k).reduce(0, +))
                            replacePSs.append(PulseStructure(tempo: 60 * Double(subH) / d, size: subH, startTime: st,
                                                             layer: relLayer, parentPulseID: lps[j].uniqueId,
                                                             primary: false, meterId: uniqueId))
                        }
                    }
                }
            }
            let riStart = removeIdxs[0], riEnd = removeIdxs[removeIdxs.count - 1]
            let deleted = Array(pulseStructures[relLayer][riStart...riEnd])
            pulseStructures[relLayer].replaceSubrange(riStart...riEnd, with: replacePSs)
            for ps in deleted {
                for p in ps.pulses { forEachCopy(of: p.uniqueId) { $0.affiliations.removeAll { $0.psId == ps.uniqueId } } }
            }
            for ps in replacePSs { propagate(ps) }
        }
    }

    /// Moves a vibhag boundary and re-spaces the matras of the segments on both sides evenly
    /// (any manual adjustment inside them is reset). Returns false, changing nothing, when the
    /// pulse is not a boundary, is the first one, or the move would empty a segment.
    @discardableResult
    mutating func offsetSegmentBoundary(_ pulseId: String, _ offset: Double) throws -> Bool {
        let matras = getMatraPulses()
        guard let pulseIdx = matras.firstIndex(where: { $0.uniqueId == pulseId }) else { return false }
        let boundaries = getSegmentBoundaryIndices()
        guard let bIdx = boundaries.firstIndex(of: pulseIdx), bIdx > 0 else { return false }
        let prevBoundaryIdx = boundaries[bIdx - 1]
        let prevSegment = Array(matras[prevBoundaryIdx..<pulseIdx])
        guard !prevSegment.isEmpty else { return false }
        let pulse = matras[pulseIdx]
        let prevStart = prevSegment[0].realTime
        let originalPrevDur = pulse.realTime - prevStart
        guard originalPrevDur > 0 else { return false }
        let newPrevDur = originalPrevDur + offset
        guard newPrevDur > 0 else { return false }
        var nextSegment: [Pulse] = []
        var newNextDur = 0.0
        if bIdx + 1 < boundaries.count {
            let nextBoundaryIdx = boundaries[bIdx + 1]
            nextSegment = Array(matras[(pulseIdx + 1)..<nextBoundaryIdx])
            newNextDur = (matras[nextBoundaryIdx].realTime - pulse.realTime) - offset
            guard newNextDur > 0 else { return false }
        } else {
            nextSegment = Array(matras[(pulseIdx + 1)...])
            if let last = nextSegment.last {
                let avg = (last.realTime - pulse.realTime) / Double(nextSegment.count)
                newNextDur = (last.realTime + avg - pulse.realTime) - offset
                guard newNextDur > 0 else { return false }
            }
        }
        let originalBoundaryTime = pulse.realTime
        try offsetPulseDirect(pulseId, offset, override: true)
        let numPrev = prevSegment.count
        for i in 1..<max(prevSegment.count, 1) {
            let p = prevSegment[i]
            let newTime = prevStart + Double(i) / Double(numPrev) * newPrevDur
            let current = findAnyCopy(of: p.uniqueId)?.realTime ?? p.realTime
            let d = newTime - current
            if abs(d) > 0.0001 { try offsetPulseDirect(p.uniqueId, d, override: true) }
        }
        if !nextSegment.isEmpty {
            let newBoundaryTime = originalBoundaryTime + offset
            let numNext = nextSegment.count + 1
            for (i, p) in nextSegment.enumerated() {
                let newTime = newBoundaryTime + Double(i + 1) / Double(numNext) * newNextDur
                let current = findAnyCopy(of: p.uniqueId)?.realTime ?? p.realTime
                let d = newTime - current
                if abs(d) > 0.0001 { try offsetPulseDirect(p.uniqueId, d, override: true) }
            }
        }
        return true
    }

    /// Re-expresses every structure so that the pulses' real times are the defaults of a tempo
    /// under which the last pulse lands where it is, plus offsets. Pulse times do not move.
    mutating func resetTempo() throws {
        let all = allPulses
        guard let lastPulse = all.last, hierarchy.count >= 1 else { return }
        let summed = hierarchy[0].total
        let multed = hierarchy.indices.reduce(1) { $0 * ($1 == 0 ? summed : getHierarchyMult($1)) }
        let bit = cycleDur / Double(multed)
        let targetLPTime = bit * Double(all.count - 1) + startTime
        guard abs(targetLPTime - lastPulse.realTime) > 1e-9 else { return }
        let lastPulseNum = all.count - 1
        let pulseProp = Double(lastPulseNum) / Double(all.count)
        let propDur = lastPulse.realTime - startTime
        let newDurTot = propDur / pulseProp
        let newCyDur = newDurTot / Double(repetitions)
        let segs = hierarchy[0].segmentsOrNil
        let newTopTempo = 60 * Double(summed) / newCyDur

        // Layer 0: cycle-relative defaults with the segment's partial time.
        let realTop = pulseStructures[0].flatMap(\.pulses).map(\.realTime)
        var tops: [(times: [Double], offsets: [Double])] = []
        for (i, ps) in pulseStructures[0].enumerated() {
            let b = newCyDur / Double(summed)
            let topHIdx = segs.map { i % $0.count } ?? 0
            let cyNum = segs.map { i / $0.count } ?? i
            let partial = segs.map { newCyDur * Double($0.prefix(topHIdx).reduce(0, +)) / Double(summed) } ?? 0
            let p = segs.map { $0.prefix(topHIdx).reduce(0, +) } ?? 0
            let times = ps.pulses.indices.map { b * Double($0) + Double(cyNum) * newCyDur + partial + startTime }
            let offsets = times.enumerated().map { tIdx, t in -t + realTop[cyNum * summed + p + tIdx] }
            tops.append((times, offsets))
        }
        for (i, tp) in tops.enumerated() {
            var ps = pulseStructures[0][i]
            ps.setTempo(newTopTempo)
            ps.setStartTime(tp.times[0])
            try ps.adjustLinearOffsets(tp.offsets, override: true)
            store(ps, at: 0, i)
        }
        // Deeper layers: uniform spacing from the start with a running counter.
        var tempo_ = newTopTempo
        var mult = summed
        for l in 1..<hierarchy.count {
            tempo_ *= Double(getHierarchyMult(l))
            mult *= getHierarchyMult(l)
            let b = newCyDur / Double(mult)
            var ct = 0
            var plan: [(times: [Double], offsets: [Double])] = []
            for ps in pulseStructures[l] {
                let times = ps.pulses.map { _ -> Double in let t = b * Double(ct) + startTime; ct += 1; return t }
                let offsets = times.enumerated().map { tIdx, t in -t + ps.pulses[tIdx].realTime }
                plan.append((times, offsets))
            }
            for (i, tp) in plan.enumerated() {
                var ps = pulseStructures[l][i]
                ps.setTempo(tempo_)
                ps.setStartTime(tp.times[0])
                try ps.adjustLinearOffsets(tp.offsets, override: true)
                store(ps, at: l, i)
            }
        }
        tempo = newTopTempo
        relCorpLims = propCorpLims.map { $0 * durTot }
        limitRelTemporalCorporeality(relCorpLims[0], relCorpLims[1])
    }
}
