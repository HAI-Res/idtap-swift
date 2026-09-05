// piece.ts addMeter / removeMeter and the meter magnet the drag-dot code uses
// (TranscriptionLayer.vue meterMagnetize / getAdjacentMeterPulse :6885).

import Foundation

public extension Piece {

    /// Adds a meter unless it overlaps an existing one (100 ms tolerance at the existing
    /// meter's end, as the web checks).
    mutating func addMeter(_ meter: Meter) throws {
        if !meters.isEmpty {
            let start = meter.startTime, end = start + meter.durTot
            let tolerance = 0.1
            for m in meters {
                let mEnd = m.startTime + m.durTot
                let c1 = m.startTime <= start && mEnd - tolerance > start
                let c2 = m.startTime < end && mEnd > end
                let c3 = m.startTime > start && mEnd < end
                if c1 || c2 || c3 { throw MeterError.message("meters overlap") }
            }
        }
        meters.append(meter)
    }

    mutating func removeMeter(id: String) throws {
        guard let idx = meters.firstIndex(where: { $0.uniqueId == id }) else { throw MeterError.message("no meter \(id)") }
        meters.remove(at: idx)
    }

    /// Replaces a meter in place (after editing a copy).
    mutating func updateMeter(_ meter: Meter) throws {
        guard let idx = meters.firstIndex(where: { $0.uniqueId == meter.uniqueId }) else { throw MeterError.message("no meter \(meter.uniqueId)") }
        meters[idx] = meter
    }

    /// The closest visible pulse time when `time` lies within a meter's visible range; the
    /// time itself otherwise. (Later meters win when ranges overlap, as the web's loop does.)
    func meterMagnetize(_ time: Double) -> Double {
        var out: Double? = nil
        for meter in meters {
            let corp = meter.realCorpTimes
            guard let start = corp.first, let end = corp.last, time >= start, time <= end else { continue }
            out = corp.min { abs($0 - time) < abs($1 - time) }
        }
        return out ?? time
    }

    enum PulseDirection: Sendable { case left, right }

    /// The next (or previous) visible pulse time across all meters whose range holds `time`.
    func adjacentMeterPulse(_ time: Double, _ direction: PulseDirection) -> Double? {
        let eps = 1e-6
        var result: Double? = nil
        for meter in meters {
            let corp = meter.realCorpTimes
            guard let start = corp.first, let end = corp.last, time >= start - eps, time <= end + eps else { continue }
            if direction == .right {
                if let next = corp.first(where: { $0 > time + eps }), result == nil || next < result! { result = next }
            } else if let prev = corp.last(where: { $0 < time - eps }), result == nil || prev > result! {
                result = prev
            }
        }
        return result
    }
}
