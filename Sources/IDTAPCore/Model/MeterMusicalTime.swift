// meter.ts getMusicalTime and its hierarchical-position helpers.

import Foundation

public struct MusicalTime: Equatable, Sendable {
    public var cycleNumber: Int
    /// One position per hierarchy level (trimmed to `referenceLevel + 1` when given).
    public var hierarchicalPosition: [Int]
    /// 0 ≤ x < 1 within the current pulse (or the reference level's span).
    public var fractionalBeat: Double
}

public extension Meter {

    func pulseIndexToHierarchicalPosition(_ pulseIndex: Int) -> [Int] {
        let within = pulseIndex % getPulsesPerCycle()
        var positions: [Int] = []
        var remaining = max(0, within)
        for level in hierarchy.indices {
            var divisor = 1
            for inner in (level + 1)..<max(hierarchy.count, level + 1) { divisor *= hierarchy[inner].total }
            positions.append(remaining / divisor)
            remaining %= divisor
        }
        return positions
    }

    func hierarchicalPositionToPulseIndex(_ positions: [Int], cycle: Int) -> Int {
        var idx = 0
        var multiplier = 1
        for level in stride(from: hierarchy.count - 1, through: 0, by: -1) {
            let pos = positions.indices.contains(level) ? positions[level] : 0
            idx += pos * multiplier
            multiplier *= hierarchy[level].total
        }
        return idx + cycle * getPulsesPerCycle()
    }

    private func levelStartTime(_ positions: [Int], cycle: Int, referenceLevel: Int) -> Double {
        var start = Array(positions.prefix(referenceLevel + 1))
        while start.count < hierarchy.count { start.append(0) }
        let idx = hierarchicalPositionToPulseIndex(start, cycle: cycle)
        let all = allPulses
        return idx < all.count ? all[idx].realTime : startTime + Double(cycle) * cycleDur
    }

    private func levelDuration(_ positions: [Int], cycle: Int, referenceLevel: Int) -> Double {
        let start = levelStartTime(positions, cycle: cycle, referenceLevel: referenceLevel)
        var next = positions
        while next.count <= referenceLevel { next.append(0) }
        next[referenceLevel] += 1
        if next[referenceLevel] >= hierarchy[referenceLevel].total {
            let nextCycle = cycle + 1
            if nextCycle >= repetitions { return startTime + Double(repetitions) * cycleDur - start }
            next[referenceLevel] = 0
            return levelStartTime(next, cycle: nextCycle, referenceLevel: referenceLevel) - start
        }
        return levelStartTime(next, cycle: cycle, referenceLevel: referenceLevel) - start
    }

    /// Where `realTime` falls in the meter, from the actual pulse times: nil outside the meter.
    func getMusicalTime(_ realTime: Double, referenceLevel: Int? = nil) throws -> MusicalTime? {
        guard realTime >= startTime else { return nil }
        let endTime = startTime + Double(repetitions) * cycleDur
        guard realTime < endTime else { return nil }
        if let r = referenceLevel {
            guard r >= 0 else { throw MeterError.message("reference_level must be non-negative, got \(r)") }
            guard r < hierarchy.count else { throw MeterError.message("reference_level \(r) exceeds hierarchy depth \(hierarchy.count)") }
        }
        let all = allPulses
        guard !all.isEmpty else { throw MeterError.message("No pulse data available for meter. Pulse data is required for musical time calculation.") }
        let perCycle = getPulsesPerCycle()
        var cycleNumber: Int? = nil
        for cycle in 0..<repetitions {
            let startIdx = cycle * perCycle
            guard startIdx < all.count else { continue }
            let cycleStart = all[startIdx].realTime
            let nextIdx = (cycle + 1) * perCycle
            let cycleEnd = nextIdx < all.count ? all[nextIdx].realTime : endTime
            if cycle == repetitions - 1 {
                if cycleStart <= realTime && realTime <= cycleEnd { cycleNumber = cycle; break }
            } else if cycleStart <= realTime && realTime < cycleEnd { cycleNumber = cycle; break }
        }
        guard let cycleNumber else { throw MeterError.message("Unable to determine cycle for time \(realTime) using pulse data") }
        let cycleStartIdx = cycleNumber * perCycle
        let cycleEndIdx = min((cycleNumber + 1) * perCycle, all.count)
        var current: Int? = nil
        for i in cycleStartIdx..<cycleEndIdx {
            if all[i].realTime <= realTime { current = i } else { break }
        }
        let currentIdx = current ?? cycleStartIdx
        let positions = pulseIndexToHierarchicalPosition(currentIdx)
        let currentTime = all[currentIdx].realTime
        var fractional: Double
        if let r = referenceLevel, r < hierarchy.count - 1 {
            let dur = levelDuration(positions, cycle: cycleNumber, referenceLevel: r)
            let st = levelStartTime(positions, cycle: cycleNumber, referenceLevel: r)
            fractional = dur > 0 ? (realTime - st) / dur : 0
        } else if currentIdx + 1 < all.count {
            let pd = all[currentIdx + 1].realTime - currentTime
            fractional = pd <= 0 ? 0 : (realTime - currentTime) / pd
        } else {
            fractional = 0
        }
        fractional = max(0, min(0.9999999999999999, fractional))
        var finalPositions = positions
        if let r = referenceLevel, r < hierarchy.count - 1 { finalPositions = Array(positions.prefix(r + 1)) }
        return MusicalTime(cycleNumber: cycleNumber, hierarchicalPosition: finalPositions, fractionalBeat: fractional)
    }
}
