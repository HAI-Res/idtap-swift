// Meter editing foundation: the shared-pulse plumbing and the PulseStructure operations
// (meter.ts PulseStructure.adjustLinearOffsets / fixOffsets / adjustProportionalOffsets /
// setTempo / setStartTime) plus the corporeal-range operations (hidePulseAndPriors,
// showPriorPulses, showLaterPulses, hidePulseAndFollowing, limitPropCorporeality).
//
// meter.ts shares one Pulse object between a parent layer and the child structure it heads;
// here a pulse is a value copied into each structure that holds it, so every mutation goes
// through `forEachCopy` / `propagate`, which keep all copies identical by uniqueId.

import Foundation

public enum MeterError: Error, Equatable, CustomStringConvertible {
    case message(String)
    public var description: String { if case .message(let m) = self { return m }; return "" }
}

func approxEqual(_ a: Double, _ b: Double, _ epsilon: Double = 0.001) -> Bool { abs(a - b) <= epsilon }

public extension PulseStructure {

    func getPulseIdxFromId(_ id: String) -> Int? { pulses.firstIndex { $0.uniqueId == id } }

    /// Sets the pulses' real times from linear offsets (seconds); refuses offsets beyond half a
    /// pulse unless `override`. A non-zero first offset re-bases the structure (`fixOffsets`).
    mutating func adjustLinearOffsets(_ offsets: [Double], override: Bool = false) throws {
        guard offsets.count == size else { throw MeterError.message("offsets must be same length as size") }
        let maxOff = 0.5 * pulseDur
        if !override, let lo = offsets.min(), let hi = offsets.max(), lo < -maxOff || hi > maxOff {
            throw MeterError.message("offsets must be between -0.5 and 0.5 of pulse duration")
        }
        linearOffsets = offsets
        proportionalOffsets = offsets.map { $0 / pulseDur }
        for i in pulses.indices where i < offsets.count {
            pulses[i].realTime = startTime + offsets[i] + Double(i) * pulseDur
        }
        fixOffsets()
    }

    mutating func fixOffsets() {
        guard let first = linearOffsets.first, first != 0 else { return }
        let newDurTot = durTot - first
        let newStartTime = startTime + first
        let newPulseDur = newDurTot / Double(size)
        startTime = newStartTime
        tempo = 60 / newPulseDur
        pulseDur = 60 / tempo   // exactly what a reload computes
        linearOffsets = pulses.enumerated().map { i, p in p.realTime - startTime - Double(i) * pulseDur }
        proportionalOffsets = linearOffsets.map { $0 / pulseDur }
    }

    mutating func adjustProportionalOffsets(_ offsets: [Double]) throws {
        guard offsets.count == size else { throw MeterError.message("offsets must be same length as size") }
        if let lo = offsets.min(), let hi = offsets.max(), lo < -0.5 || hi > 0.5 {
            throw MeterError.message("offsets must be between -0.5 and 0.5")
        }
        proportionalOffsets = offsets
        linearOffsets = offsets.map { $0 * pulseDur }
        for i in pulses.indices where i < linearOffsets.count {
            pulses[i].realTime = startTime + linearOffsets[i] + Double(i) * pulseDur
        }
        fixOffsets()
    }

    /// Re-times the pulses at a new tempo, keeping the proportional offsets.
    mutating func setTempo(_ newTempo: Double) {
        let newPulseDur = 60 / newTempo
        for i in pulses.indices {
            let o = i < proportionalOffsets.count ? proportionalOffsets[i] : 0
            pulses[i].realTime = startTime + o * newPulseDur + Double(i) * newPulseDur
        }
        pulseDur = newPulseDur
        tempo = newTempo
    }

    mutating func setStartTime(_ newStartTime: Double) {
        for i in pulses.indices {
            let o = i < proportionalOffsets.count ? proportionalOffsets[i] : 0
            pulses[i].realTime = newStartTime + o * pulseDur + Double(i) * pulseDur
        }
        startTime = newStartTime
    }
}

public extension Meter {

    // MARK: - Shared-pulse plumbing

    /// Applies `body` to every copy of the pulse across all layers.
    mutating func forEachCopy(of id: String, _ body: (inout Pulse) -> Void) {
        for l in pulseStructures.indices {
            for p in pulseStructures[l].indices {
                for i in pulseStructures[l][p].pulses.indices where pulseStructures[l][p].pulses[i].uniqueId == id {
                    body(&pulseStructures[l][p].pulses[i])
                }
            }
        }
    }

    /// After a structure changed its pulses, mirrors their real times and affiliations into
    /// every other copy.
    mutating func propagate(_ ps: PulseStructure) {
        for pulse in ps.pulses {
            forEachCopy(of: pulse.uniqueId) { copy in
                copy.realTime = pulse.realTime
                copy.affiliations = pulse.affiliations
                copy.corporeal = pulse.corporeal
            }
        }
    }

    /// Writes a structure back into its slot and propagates its pulses.
    mutating func store(_ ps: PulseStructure, at layer: Int, _ idx: Int) {
        pulseStructures[layer][idx] = ps
        propagate(ps)
    }

    func pulseStructureIndex(id: String) -> (layer: Int, idx: Int)? {
        for l in pulseStructures.indices {
            if let i = pulseStructures[l].firstIndex(where: { $0.uniqueId == id }) { return (l, i) }
        }
        return nil
    }

    func getPSFromId(_ id: String) throws -> PulseStructure {
        guard let (l, i) = pulseStructureIndex(id: id) else { throw MeterError.message("PulseStructure with ID \(id) not found") }
        return pulseStructures[l][i]
    }

    /// The pulse with this id as the deepest layer sees it.
    func getPulseFromId(_ id: String) -> Pulse? {
        allPulses.first { $0.uniqueId == id }
    }

    func cycleOfPulse(_ id: String) -> Int? {
        guard let idx = allPulses.firstIndex(where: { $0.uniqueId == id }), repetitions > 0 else { return nil }
        let perCycle = Double(allPulses.count) / Double(repetitions)
        return Int(floor(Double(idx) / perCycle))
    }

    func getHierarchyMult(_ layer: Int) -> Int {
        hierarchy.indices.contains(layer) ? hierarchy[layer].total : 1
    }

    /// Makes a child structure headed by the pulse `parentId` (shared, as in TS) and records
    /// the affiliation on every copy of the parent.
    mutating func makeChildStructure(parentId: String, duration: Double, size: Int,
                                     frontWeighted: Bool = true, layer: Int) -> PulseStructure {
        guard let parent = findAnyCopy(of: parentId) else {
            return PulseStructure(tempo: 60 * Double(size) / duration, size: size, layer: layer, meterId: uniqueId)
        }
        let (ps, aff) = PulseStructure.fromPulse(parent, duration: duration, size: size,
                                                 frontWeighted: frontWeighted, layer: layer)
        forEachCopy(of: parentId) { $0.affiliations.append(aff) }
        var child = ps
        let idx = frontWeighted ? 0 : child.pulses.count - 1
        if let updated = findAnyCopy(of: parentId), child.pulses.indices.contains(idx) { child.pulses[idx] = updated }
        return child
    }

    func findAnyCopy(of id: String) -> Pulse? {
        for layer in pulseStructures { for ps in layer { if let p = ps.pulses.first(where: { $0.uniqueId == id }) { return p } } }
        return nil
    }

    // MARK: - Corporeal range

    /// Limits the visible (corporeal) range by proportions of the meter's duration. Defaults
    /// keep the current limits; the end proportion snaps to 1 within 0.001.
    mutating func limitPropCorporeality(propStartTime: Double? = nil, propEndTime: Double? = nil) throws {
        let ps = propStartTime ?? propCorpLims[0]
        var pe = propEndTime ?? propCorpLims[1]
        if approxEqual(1, pe) { pe = 1 }
        guard ps >= 0, ps <= 1 else { throw MeterError.message("Invalid proportional start time: \(ps)") }
        guard pe >= 0, pe <= 1 else { throw MeterError.message("Invalid proportional end time: \(pe)") }
        guard ps < pe else { throw MeterError.message("Proportional start time must be less than proportional end time") }
        limitRealTemporalCorporeality(startTime + ps * durTot, startTime + pe * durTot)
    }

    /// Hides this pulse and everything before it. (As in meter.ts the proportion is taken from
    /// the pulse's ABSOLUTE time over the duration, which is only right for a meter at 0.)
    mutating func hidePulseAndPriors(_ pulseId: String) throws {
        guard let p = getPulseFromId(pulseId) else { throw MeterError.message("Pulse \(pulseId) not found") }
        try limitPropCorporeality(propStartTime: Double.ulpOfOne + p.realTime / durTot)
    }

    mutating func showPriorPulses() throws { try limitPropCorporeality(propStartTime: 0) }
    mutating func showLaterPulses() throws { try limitPropCorporeality(propEndTime: 1) }

    mutating func hidePulseAndFollowing(_ pulseId: String) throws {
        guard let p = getPulseFromId(pulseId) else { throw MeterError.message("Pulse \(pulseId) not found") }
        try limitPropCorporeality(propEndTime: p.realTime / durTot - Double.ulpOfOne)
    }

    // MARK: - Segments (meter.ts getSegmentBoundaryIndices & co)

    func getMatraPulses() -> [Pulse] { allPulses.filter { $0.lowestLayer == 0 } }

    /// Matra indices (across all cycles) where a vibhag begins; empty for a flat hierarchy.
    func getSegmentBoundaryIndices() -> [Int] {
        guard let segs = hierarchy.first?.segmentsOrNil, hierarchy.count >= 2 else { return [] }
        let perCycle = segs.reduce(0, +)
        var out: [Int] = []
        for cycle in 0..<repetitions {
            var cum = 0
            for s in segs { out.append(cycle * perCycle + cum); cum += s }
        }
        return out
    }

    func isSegmentBoundary(_ pulseId: String) -> Bool {
        guard let idx = getMatraPulses().firstIndex(where: { $0.uniqueId == pulseId }) else { return false }
        return getSegmentBoundaryIndices().contains(idx)
    }

    func getSegmentForMatraIndex(_ matraIdx: Int) -> (start: Int, end: Int)? {
        guard let segs = hierarchy.first?.segmentsOrNil else { return nil }
        let all = getSegmentBoundaryIndices() + [segs.reduce(0, +) * repetitions]
        for i in 0..<(all.count - 1) where matraIdx >= all[i] && matraIdx < all[i + 1] {
            return (all[i], all[i + 1])
        }
        return nil
    }
}
