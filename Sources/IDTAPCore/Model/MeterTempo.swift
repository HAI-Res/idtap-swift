// meter.ts adjustTempo / setStartTime / adjustStartTime / trimEndTime.

import Foundation

public extension Meter {

    /// Scales every structure about the meter's start to a new tempo.
    mutating func adjustTempo(_ newTempo: Double) throws {
        let ratio = tempo / newTempo
        for l in pulseStructures.indices {
            for i in pulseStructures[l].indices {
                var ps = pulseStructures[l][i]
                ps.setStartTime(startTime + (ps.startTime - startTime) * ratio)
                ps.setTempo(ps.tempo / ratio)
                store(ps, at: l, i)
            }
        }
        tempo = newTempo
        try limitPropCorporeality()
    }

    mutating func setStartTime(_ newStartTime: Double) throws {
        let offset = newStartTime - startTime
        for l in pulseStructures.indices {
            for i in pulseStructures[l].indices {
                var ps = pulseStructures[l][i]
                ps.setStartTime(ps.startTime + offset)
                store(ps, at: l, i)
            }
        }
        startTime = newStartTime
        try limitPropCorporeality()
    }

    mutating func adjustStartTime(_ offset: Double) throws {
        guard startTime + offset >= 0 else { throw MeterError.message("Cannot adjust start time to negative value") }
        try setStartTime(startTime + offset)
    }

    enum TrimAnchor: Sendable { case vibhag, matra }

    /// Re-derives the tempo so the meter ends one average pulse after the last visible anchor
    /// (vibhag boundary, or matra), redistributing the trailing matras and subdivisions evenly,
    /// then re-expresses every structure without moving any pulse.
    mutating func trimEndTime(anchor: TrimAnchor = .vibhag) throws {
        let corp = allCorporealPulses
        guard corp.count >= 2 else { return }
        let matraPulses = corp.filter { $0.lowestLayer == 0 }
        guard matraPulses.count >= 2 else { return }
        let segs = hierarchy.first?.segmentsOrNil
        var anchorPulses: [Pulse]
        if anchor == .vibhag, segs != nil {
            let allMatras = getMatraPulses()
            let corpIds = Set(corp.map(\.uniqueId))
            anchorPulses = getSegmentBoundaryIndices().compactMap { allMatras.indices.contains($0) ? allMatras[$0] : nil }
                .filter { corpIds.contains($0.uniqueId) }
            if anchorPulses.count < 2 { anchorPulses = matraPulses }
        } else {
            anchorPulses = matraPulses
        }
        guard anchorPulses.count >= 2 else { return }
        let pulsesPerCycle = (anchor == .vibhag && segs != nil) ? segs!.count : hierarchy[0].total
        let lastCycle = anchorPulses.count > pulsesPerCycle ? Array(anchorPulses.suffix(pulsesPerCycle)) : anchorPulses
        let times = lastCycle.map(\.realTime)
        let diffs = (1..<times.count).map { times[$0] - times[$0 - 1] }
        let avgDur = diffs.reduce(0, +) / Double(diffs.count)
        let lastAnchorTime = times[times.count - 1]
        let targetEndTime = lastAnchorTime + avgDur

        if anchor == .vibhag, segs != nil {
            let allMatras = getMatraPulses()
            let lastAnchor = lastCycle[lastCycle.count - 1]
            if let lastAnchorIdx = allMatras.firstIndex(where: { $0.uniqueId == lastAnchor.uniqueId }) {
                let lastSegment = Array(allMatras[(lastAnchorIdx + 1)...])
                if !lastSegment.isEmpty {
                    let segmentDur = targetEndTime - lastAnchorTime
                    let matraDur = segmentDur / Double(lastSegment.count + 1)
                    for (i, p) in lastSegment.enumerated() {
                        let newTime = lastAnchorTime + Double(i + 1) * matraDur
                        let cur = findAnyCopy(of: p.uniqueId)?.realTime ?? p.realTime
                        let d = newTime - cur
                        if abs(d) > 0.0001 { try offsetPulseDirect(p.uniqueId, d, override: true) }
                    }
                    let subdivs = allPulses.filter { ($0.lowestLayer ?? 0) > 0 && $0.realTime > lastAnchorTime && $0.realTime < targetEndTime + 0.5 }
                        .sorted { $0.realTime < $1.realTime }
                    if !subdivs.isEmpty {
                        let subdivsPerMatra = hierarchy.count > 1 ? (hierarchy[1].segmentsOrNil == nil ? hierarchy[1].total : 1) : 1
                        let n = lastSegment.count
                        var subdivIdx = 0
                        for seg in 0...n {
                            let segStart = seg == 0 ? lastAnchorTime : lastAnchorTime + Double(seg) * matraDur
                            let segEnd = seg == n ? targetEndTime : lastAnchorTime + Double(seg + 1) * matraDur
                            let subdivDur = (segEnd - segStart) / Double(subdivsPerMatra)
                            var i = 0
                            while i < subdivsPerMatra - 1 && subdivIdx < subdivs.count {
                                let s = subdivs[subdivIdx]
                                let newTime = segStart + Double(i + 1) * subdivDur
                                let cur = findAnyCopy(of: s.uniqueId)?.realTime ?? s.realTime
                                let d = newTime - cur
                                if abs(d) > 0.0001 { try offsetPulseDirect(s.uniqueId, d, override: true) }
                                subdivIdx += 1
                                i += 1
                            }
                        }
                    }
                }
            }
        }
        if anchor == .matra {
            let lastMatra = lastCycle[lastCycle.count - 1]
            let all = allPulses
            if let idx = all.firstIndex(where: { $0.uniqueId == lastMatra.uniqueId }) {
                let subdivs = all[(idx + 1)...].filter { ($0.lowestLayer ?? 0) > 0 }
                if !subdivs.isEmpty {
                    let subdivDur = (targetEndTime - lastAnchorTime) / Double(subdivs.count + 1)
                    for (i, p) in subdivs.enumerated() {
                        let newTime = lastAnchorTime + Double(i + 1) * subdivDur
                        let cur = findAnyCopy(of: p.uniqueId)?.realTime ?? p.realTime
                        let d = newTime - cur
                        if abs(d) > 0.0001 { try offsetPulseDirect(p.uniqueId, d, override: true) }
                    }
                }
            }
        }

        let targetDurTot = targetEndTime - startTime
        let matrasPerCycle = hierarchy[0].total
        tempo = 60 * Double(matrasPerCycle) * Double(repetitions) / targetDurTot
        let currentTimes = Dictionary(allPulseStructures.flatMap(\.pulses).map { ($0.uniqueId, $0.realTime) }, uniquingKeysWith: { a, _ in a })
        let newCycleDur = cycleDur
        for l in pulseStructures.indices {
            for i in pulseStructures[l].indices {
                var ps = pulseStructures[l][i]
                let newPSTempo = 60 * Double(matrasPerCycle) / newCycleDur
                let newPulseDur = 60 / newPSTempo / Double(l == 0 ? 1 : hierarchy[l].total)
                _ = newPSTempo
                let defaultStart: Double
                if let segs {
                    defaultStart = startTime + Double(i / segs.count) * newCycleDur
                        + newCycleDur * Double(segs.prefix(i % segs.count).reduce(0, +)) / Double(matrasPerCycle)
                } else {
                    defaultStart = startTime + Double(i) * newCycleDur
                }
                let newOffsets = ps.pulses.enumerated().map { pIdx, pulse -> Double in
                    guard let actual = currentTimes[pulse.uniqueId] else { return 0 }
                    return actual - (defaultStart + Double(pIdx) * newPulseDur)
                }
                // DIVERGENCE (deliberate): meter.ts stores the matra tempo on every layer's
                // structure with a pulse duration that contradicts it; a reload derives
                // pulseDur from tempo, so store the layer's own tempo and keep them consistent.
                ps.tempo = 60 / newPulseDur
                ps.pulseDur = 60 / ps.tempo
                ps.startTime = defaultStart
                ps.linearOffsets = newOffsets
                ps.proportionalOffsets = newOffsets.map { $0 / newPulseDur }
                pulseStructures[l][i] = ps
            }
        }
        relCorpLims = propCorpLims.map { $0 * durTot }
        // DIVERGENCE (deliberate): meter.ts leaves the pulses' corporeal flags stale here until
        // the next limit call; re-applying keeps flags and limits consistent (and reloadable).
        limitRelTemporalCorporeality(relCorpLims[0], relCorpLims[1])
    }
}
