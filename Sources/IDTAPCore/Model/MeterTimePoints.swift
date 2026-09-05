// meter.ts addTimePoints / fromTimePoints / findClosestIdxs: building and extending a meter
// from tapped times.

import Foundation

/// meter.ts `findClosestIdxs`: for each trial the index of the closest unused item.
public func findClosestIdxs(_ trials: [Double], _ items: [Double]) -> [Int] {
    var used = Set<Int>()
    return trials.map { trial in
        let candidates = items.enumerated().filter { !used.contains($0.offset) }
            .map { (abs(trial - $0.element), $0.offset) }
            .sorted { $0.0 < $1.0 }
        let idx = candidates.first?.1 ?? 0
        used.insert(idx)
        return idx
    }
}

public extension Meter {

    /// Extends the meter to cover new tapped times (all after the last pulse): the last
    /// segment's matras are first re-spaced toward the first new point, cycles are added to
    /// reach the last point, then the pulses at `layer` closest to the points are moved onto them.
    mutating func addTimePoints(_ rawPoints: [Double], layer: Int = 1) throws {
        let timePoints = rawPoints.sorted()
        guard let firstPoint = timePoints.first, let lastPoint = timePoints.last else { return }
        guard let lastRealTime = realTimes.last, firstPoint >= lastRealTime else {
            throw MeterError.message("timePoints must be greater than last realTime")
        }
        if hierarchy.first?.segmentsOrNil != nil {
            let matras = getMatraPulses()
            let boundaries = getSegmentBoundaryIndices()
            if let lastBoundaryIdx = boundaries.last, matras.indices.contains(lastBoundaryIdx) {
                let segmentStart = matras[lastBoundaryIdx].realTime
                let newSegmentDur = firstPoint - segmentStart
                let inLast = Array(matras[(lastBoundaryIdx + 1)...])
                if !inLast.isEmpty && newSegmentDur > 0 {
                    let n = inLast.count + 1
                    for (i, p) in inLast.enumerated() {
                        let newTime = segmentStart + Double(i + 1) / Double(n) * newSegmentDur
                        let cur = findAnyCopy(of: p.uniqueId)?.realTime ?? p.realTime
                        let d = newTime - cur
                        if abs(d) > 0.0001 { try offsetPulseDirect(p.uniqueId, d, override: true) }
                    }
                }
            }
        }
        let curEndTime = durTot + startTime
        var summed = hierarchy[0].total
        if layer > 0 {
            for l in 1...layer where l < hierarchy.count { summed *= hierarchy[l].total }
        }
        let beatDur = cycleDur / Double(summed)
        var predicted: [Double] = []
        var cTime = curEndTime
        while cTime < lastPoint + beatDur || predicted.count < timePoints.count {
            predicted.append(cTime)
            cTime += beatDur
        }
        let idxs = findClosestIdxs(timePoints, predicted)
        let lastIdx = idxs[idxs.count - 1]
        let lastOnBoundary = lastIdx > 0 && lastIdx % summed == 0
        let cycleIdxs = lastOnBoundary ? Array(idxs.dropLast()) : idxs
        let cycleNums = cycleIdxs.map { $0 / summed }
        guard layer < pulseStructures.count else { throw MeterError.message("no layer \(layer)") }
        let prevPLen = pulseStructures[layer].flatMap(\.pulses).count
        try growCycles((cycleNums.max() ?? 0) + 1)
        let pulseIdxs = lastOnBoundary ? Array(idxs.dropLast()) : idxs
        for l in 0...layer {
            for (i, idx) in pulseIdxs.enumerated() {
                let layerPulses = pulseStructures[layer].flatMap(\.pulses)
                guard layerPulses.indices.contains(prevPLen + idx) else { continue }
                let pulse = layerPulses[prevPLen + idx]
                let offset = timePoints[i] - pulse.realTime
                if l == pulse.lowestLayer { try offsetPulseDirect(pulse.uniqueId, offset, override: true) }
            }
        }
    }

    /// Builds a meter whose matras (or, with `layer: 1`, whose subdivisions) land on tapped
    /// times: the average spacing gives the tempo, missing taps are interpolated, big gaps get
    /// a midpoint inserted, and each pulse is then offset onto its tap.
    static func fromTimePoints(_ rawPoints: [Double], hierarchy: [HierarchyLevel], repetitions: Int = 1,
                               layer: Int = 0, talaName: String? = nil) throws -> Meter {
        var timePoints = rawPoints
        guard timePoints.count >= 2 else { throw MeterError.message("Must provide at least two timePoints") }
        guard !hierarchy.isEmpty else { throw MeterError.message("Must provide at least one hierarchy") }
        var repetitions = repetitions
        if layer == 1 {
            let layer0Size = hierarchy[0].total
            let avg = (timePoints[timePoints.count - 1] - timePoints[0]) / Double(timePoints.count - 1)
            while timePoints.count < layer0Size + 1 { timePoints.append(timePoints[timePoints.count - 1] + avg) }
        }
        if layer == 0, let segs = hierarchy[0].segmentsOrNil {
            let numVibhags = segs.count
            if timePoints.count <= numVibhags + 1 {
                let avg = (timePoints[timePoints.count - 1] - timePoints[0]) / Double(timePoints.count - 1)
                while timePoints.count < numVibhags + 1 { timePoints.append(timePoints[timePoints.count - 1] + avg) }
                var matraPoints: [Double] = []
                for v in 0..<numVibhags {
                    let vs = timePoints[v], ve = timePoints[v + 1]
                    let matraDur = (ve - vs) / Double(segs[v])
                    for m in 0..<segs[v] { matraPoints.append(vs + Double(m) * matraDur) }
                }
                matraPoints.append(timePoints[numVibhags])
                timePoints = matraPoints
            }
        }
        func stats(_ tps: [Double]) -> (pulseDur: Double, tpDiffs: [Double]) {
            let diffs = (0..<(tps.count - 1)).map { tps[$0 + 1] - tps[$0] }
            let pd = diffs.reduce(0, +) / Double(diffs.count)
            let zerod = tps.map { $0 - tps[0] }
            let tpDiffs = zerod.enumerated().map { i, z in (z - pd * Double(i)) / pd }
            return (pd, tpDiffs)
        }
        let initTimepoints = timePoints
        var (pulseDur, tpDiffs) = stats(timePoints)
        while tpDiffs.contains(where: { abs($0) > 0.4 }) {
            let absD = tpDiffs.map { abs($0) }
            let biggest = absD.indices.max { absD[$0] < absD[$1] }!
            if tpDiffs[biggest] > 0 {
                timePoints.insert((timePoints[biggest - 1] + timePoints[biggest]) / 2, at: biggest)
            } else {
                timePoints.insert((timePoints[biggest] + timePoints[biggest + 1]) / 2, at: biggest + 1)
            }
            (pulseDur, tpDiffs) = stats(timePoints)
        }
        if layer == 1, hierarchy.count > 1 {
            let s = hierarchy[1].total
            timePoints = timePoints.enumerated().filter { $0.offset % s == 0 }.map(\.element)
        }
        let numPulses = timePoints.count - 1
        while hierarchy[0].total * repetitions < numPulses { repetitions += 1 }
        (pulseDur, _) = stats(timePoints)
        let tempo = 60 / pulseDur
        let vibhaga = talaName.flatMap { Meter.talaPresets[$0]?.vibhaga }
        var meter = Meter(hierarchy: hierarchy, startTime: timePoints[0], tempo: tempo,
                          repetitions: repetitions, talaName: talaName, vibhaga: vibhaga)
        let metric = meter.getMatraPulses()
        let n = min(timePoints.count, metric.count)
        for i in 1..<max(n, 1) {
            let diff = timePoints[i] - metric[i].realTime
            try meter.offsetPulseDirect(metric[i].uniqueId, diff)
        }
        if layer == 1, meter.pulseStructures.count > 1 {
            var otpCt = 0
            for ps in meter.pulseStructures[1] {
                let psTimes = ps.pulses.map(\.realTime)
                for (i, mt) in psTimes.enumerated() where i > 0 {
                    let k = otpCt + i
                    if initTimepoints.indices.contains(k) {
                        try meter.offsetPulseDirect(ps.pulses[i].uniqueId, initTimepoints[k] - mt)
                    }
                }
                otpCt += psTimes.count
            }
        }
        return meter
    }
}
