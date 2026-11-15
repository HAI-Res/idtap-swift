import Foundation

/// Turns a hand-drawn stroke into ONE trajectory: the simplest shape that follows it.
///
/// A drawn line wobbles, so following every bump gives a Simple Multiple with many dots. This
/// tries the shapes in order of how many dots they need — Fixed (1 pitch), the Bends (2),
/// the Ladles and a 3-dot Simple Multiple, then Simple Multiples of 4… `maxPoints` dots — and
/// keeps the first group whose best fit stays within `tolerance` (RMS, in log2 frequency) of
/// the stroke. The curves are those of `Trajectory.compute` with the default slope (2).
public enum StrokeFit {

    public struct Result: Equatable, Sendable {
        public var id: Int
        public var points: [TrajectoryPoint]
        /// RMS distance from the stroke, in log2 frequency.
        public var error: Double
    }

    /// About a third of a semitone: the wobble of a hand on a trackpad.
    public static let defaultTolerance = 0.03

    public static func fit(_ stroke: [TrajectoryPoint], tolerance: Double = defaultTolerance,
                           maxPoints: Int = 5, samples: Int = 64) -> Result? {
        let pts = stroke.sorted { $0.time < $1.time }
        guard pts.count >= 2, let t0 = pts.first?.time, let t1 = pts.last?.time, t1 > t0 else { return nil }
        let span = t1 - t0
        // Resample evenly in time, so a slow part of the stroke doesn't outweigh a fast one.
        let xs = (0..<samples).map { Double($0) / Double(samples - 1) }
        let ys = xs.map { lf(at: t0 + $0 * span, in: pts) }

        // The ends: averaged over the first and last few samples, which steadies a shaky
        // start or finish.
        let edge = max(1, samples / 16)
        let a = ys.prefix(edge).reduce(0, +) / Double(edge)
        let b = ys.suffix(edge).reduce(0, +) / Double(edge)

        func rms(_ f: (Double) -> Double) -> Double {
            sqrt(zip(xs, ys).map { pow(f($0) - $1, 2) }.reduce(0, +) / Double(xs.count))
        }
        func point(_ x: Double, _ y: Double) -> TrajectoryPoint { TrajectoryPoint(time: t0 + x * span, logFreq: y) }
        typealias Candidate = (id: Int, knots: [(Double, Double)], err: Double)

        var groups: [[Candidate]] = []
        let mean = ys.reduce(0, +) / Double(ys.count)
        groups.append([(0, [(0, mean), (1, mean)], rms { _ in mean })])
        groups.append([
            (1, [(0, a), (1, b)], rms { cosine($0, a, b) }),
            (2, [(0, a), (1, b)], rms { (a - b) * pow(1 - $0, 2) + b }),
            (3, [(0, a), (1, b)], rms { (b - a) * pow($0, 2) + a }),
        ])

        // Three dots: the turn is where the stroke strays furthest from the line between its ends.
        var three: [Candidate] = []
        if let k = (1..<(samples - 1)).max(by: { abs(ys[$0] - (a + (b - a) * xs[$0])) < abs(ys[$1] - (a + (b - a) * xs[$1])) }) {
            let xm = xs[k], m = ys[k]
            let knots = [(0.0, a), (xm, m), (1.0, b)]
            three.append((4, knots, rms { x in x < xm ? (a - m) * pow(1 - x / xm, 2) + m : cosine((x - xm) / (1 - xm), m, b) }))
            three.append((5, knots, rms { x in x < xm ? cosine(x / xm, a, m) : (b - m) * pow((x - xm) / (1 - xm), 2) + m }))
        }
        // Simple Multiples, growing one dot at a time where the fit is worst.
        var knots = [(0.0, a), (1.0, b)]
        var multiples: [Candidate] = []
        let minGap = 0.04
        while knots.count < maxPoints {
            let chain = knots
            let worst = (1..<(samples - 1))
                .filter { i in chain.allSatisfy { abs($0.0 - xs[i]) >= minGap } }
                .max { abs(multiple(xs[$0], chain) - ys[$0]) < abs(multiple(xs[$1], chain) - ys[$1]) }
            guard let i = worst else { break }
            knots.append((xs[i], ys[i]))
            knots.sort { $0.0 < $1.0 }
            let ks = knots
            multiples.append((6, ks, rms { multiple($0, ks) }))
        }
        if let first = multiples.first { three.append(first) }
        groups.append(three)
        for c in multiples.dropFirst() { groups.append([c]) }

        let bests = groups.compactMap { $0.min { $0.err < $1.err } }
        guard let chosen = bests.first(where: { $0.err <= tolerance }) ?? bests.min(by: { $0.err < $1.err }) else { return nil }
        return Result(id: chosen.id, points: chosen.knots.map { point($0.0, $0.1) }, error: chosen.err)
    }

    /// The half-cosine glide of a Bend (Simple), as `Trajectory.id1`.
    static func cosine(_ x: Double, _ a: Double, _ b: Double) -> Double {
        (cos(Double.pi * (x + 1)) / 2 + 0.5) * (b - a) + a
    }

    /// A Simple Multiple (`Trajectory.id6`) through `knots` (x in 0…1, sorted).
    static func multiple(_ x: Double, _ knots: [(Double, Double)]) -> Double {
        guard let i = knots.indices.dropLast().last(where: { knots[$0].0 <= x }) else { return knots[0].1 }
        let (x0, y0) = knots[i], (x1, y1) = knots[i + 1]
        return x1 > x0 ? cosine((x - x0) / (x1 - x0), y0, y1) : y1
    }

    /// The stroke's pitch at `t`, straight between its points.
    static func lf(at t: Double, in pts: [TrajectoryPoint]) -> Double {
        guard let j = pts.firstIndex(where: { $0.time >= t }) else { return pts[pts.count - 1].logFreq }
        guard j > 0 else { return pts[0].logFreq }
        let p = pts[j - 1], q = pts[j]
        return q.time > p.time ? p.logFreq + (q.logFreq - p.logFreq) * (t - p.time) / (q.time - p.time) : q.logFreq
    }
}
