// meter.ts growCycle(s) / shrinkCycle(s) / growLayer(s) / shrinkLayer(s) / alterLayer.

import Foundation

public extension Meter {

    /// Appends one cycle (after `resetTempo`), stretching the corporeal end limit with it.
    mutating func growCycle() throws {
        try resetTempo()
        let cycle = Meter.buildCycle(rep: repetitions, hierarchy: hierarchy, cycleDur: cycleDur,
                                     startTime: startTime, meterId: uniqueId)
        for i in cycle.indices where i < pulseStructures.count { pulseStructures[i].append(contentsOf: cycle[i]) }
        repetitions += 1
        let mult = Double(repetitions) / Double(repetitions - 1)
        if relCorpLims.count > 1 { relCorpLims[1] *= mult }
        limitRelTemporalCorporeality(relCorpLims[0], relCorpLims[1])
    }

    mutating func growCycles(_ n: Int) throws { for _ in 0..<max(n, 0) { try growCycle() } }

    mutating func shrinkCycle() throws {
        guard repetitions > 1 else { throw MeterError.message("Cannot shrink meter with only one cycle") }
        for i in hierarchy.indices where i < pulseStructures.count {
            let perCycle = pulseStructures[i].count / repetitions
            pulseStructures[i] = Array(pulseStructures[i].prefix(perCycle * (repetitions - 1)))
        }
        repetitions -= 1
        let mult = Double(repetitions) / Double(repetitions + 1)
        if relCorpLims.count > 1 { relCorpLims[1] *= mult }
        limitRelTemporalCorporeality(relCorpLims[0], relCorpLims[1])
    }

    mutating func shrinkCycles(_ n: Int) throws { for _ in 0..<max(n, 0) { try shrinkCycle() } }

    /// Removes the deepest layer and its affiliations.
    mutating func shrinkLayer() throws {
        guard hierarchy.count > 1 else { throw MeterError.message("Cannot shrink meter with only one layer") }
        let layer = hierarchy.count - 1
        for l in pulseStructures.indices {
            for p in pulseStructures[l].indices {
                for i in pulseStructures[l][p].pulses.indices {
                    pulseStructures[l][p].pulses[i].affiliations.removeAll { $0.layer == layer }
                }
            }
        }
        hierarchy.removeLast()
        pulseStructures.removeLast()
    }

    mutating func shrinkLayers(_ n: Int) throws {
        guard n <= hierarchy.count - 1 else { throw MeterError.message("Cannot shrink meter below one layer") }
        for _ in 0..<max(n, 0) { try shrinkLayer() }
    }

    /// Adds a layer that subdivides every leaf pulse by `h`, each child spanning the gap to the
    /// next leaf (the last one to the end of the meter).
    mutating func growLayer(_ h: HierarchyLevel) {
        hierarchy.append(h)
        let times = realTimes
        var durs = (0..<max(times.count - 1, 0)).map { times[$0 + 1] - times[$0] }
        durs.append(cycleDur * Double(repetitions) - durs.reduce(0, +))
        let newLayer = pulseStructures.count
        let lastPSs = pulseStructures[newLayer - 1]
        var newPSs: [PulseStructure] = []
        var ct = 0
        for ps in lastPSs {
            for p in ps.pulses {
                let dur = durs[ct]
                switch h {
                case .count(let n):
                    newPSs.append(makeChildStructure(parentId: p.uniqueId, duration: dur, size: n, layer: newLayer))
                case .segments(let segs):
                    let summed = segs.reduce(0, +)
                    let beatDur = dur / Double(summed)
                    for (j, subH) in segs.enumerated() {
                        let shares = ps.frontWeighted ? j == 0 : j == segs.count - 1
                        if shares {
                            newPSs.append(makeChildStructure(parentId: p.uniqueId, duration: beatDur * Double(subH),
                                                             size: subH, frontWeighted: ps.frontWeighted, layer: newLayer))
                        } else {
                            let st = p.realTime + beatDur * Double(segs.prefix(j).reduce(0, +))
                            newPSs.append(PulseStructure(tempo: 60 / beatDur, size: subH, startTime: st, layer: newLayer,
                                                         parentPulseID: p.uniqueId, primary: false,
                                                         segmentedMeterIdx: j, meterId: uniqueId))
                        }
                    }
                }
                ct += 1
            }
        }
        pulseStructures.append(newPSs)
        // The parents' new affiliations must reach the copies held by the new structures.
        for ps in newPSs { propagate(ps) }
        for i in newPSs.indices {
            for j in pulseStructures[newLayer][i].pulses.indices {
                let id = pulseStructures[newLayer][i].pulses[j].uniqueId
                if let latest = findAnyCopy(of: id) { pulseStructures[newLayer][i].pulses[j].affiliations = latest.affiliations }
            }
        }
    }

    mutating func growLayers(_ hs: [HierarchyLevel]) { for h in hs { growLayer(h) } }

    /// Replaces layer `layer`'s hierarchy and rebuilds it and everything below it.
    mutating func alterLayer(_ layer: Int, _ h: HierarchyLevel) throws {
        guard layer <= hierarchy.count - 1 else { throw MeterError.message("Layer \(layer) does not exist") }
        hierarchy[layer] = h
        let copy = hierarchy
        try shrinkLayers(hierarchy.count - layer)
        growLayers(Array(copy[layer...]))
    }
}
