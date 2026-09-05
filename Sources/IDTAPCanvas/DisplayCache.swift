// DisplayCache — the drawable form of a DisplayPiece.
//
// Built once when the piece changes (not per frame, not per viewport): one CGPath per
// trajectory in (seconds, log2 Hz) space plus its bounds, and a coarse time index so a frame
// only touches what is on screen. Drawing transforms these through the viewport; hit testing
// strokes them.

import CoreGraphics
import Foundation

public final class DisplayCache {

    public struct Entry {
        public let trajectory: DisplayTrajectory
        /// The polyline in (seconds, log2 Hz). Empty for a trajectory with < 2 points.
        public let path: CGPath
        /// Bounds in (seconds, log2 Hz): origin.x = start time, origin.y = lowest logFreq.
        public let bounds: CGRect
        public var startTime: Double { Double(bounds.minX) }
        public var endTime: Double { Double(bounds.maxX) }
    }

    public let piece: DisplayPiece
    public private(set) var entries: [Entry] = []
    /// Markers sorted by time.
    public private(set) var markers: [DisplayMarker] = []

    /// Seconds per index bucket. 10 s keeps the index tiny for a 30-minute piece (180 buckets)
    /// while cutting a full scan down to a handful of entries.
    private let bucketSeconds: Double = 10
    private var entryBuckets: [Int: [Int]] = [:]
    private var markerBuckets: [Int: [Int]] = [:]

    public init(piece: DisplayPiece) {
        self.piece = piece
        buildEntries()
        buildMarkers()
    }

    private func buildEntries() {
        entries.reserveCapacity(piece.trajectories.count)
        for traj in piece.trajectories {
            guard traj.points.count >= 2 else { continue }
            let path = CGMutablePath()
            var minT = Double.infinity, maxT = -Double.infinity
            var minL = Double.infinity, maxL = -Double.infinity
            for (i, p) in traj.points.enumerated() {
                let pt = CGPoint(x: p.t, y: p.lf)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                minT = min(minT, p.t); maxT = max(maxT, p.t)
                minL = min(minL, p.lf); maxL = max(maxL, p.lf)
            }
            let bounds = CGRect(x: minT, y: minL, width: max(maxT - minT, 0), height: max(maxL - minL, 0))
            entries.append(Entry(trajectory: traj, path: path.copy()!, bounds: bounds))
        }
        entries.sort { $0.startTime < $1.startTime }
        for (i, e) in entries.enumerated() {
            for b in bucketRange(e.startTime, e.endTime) { entryBuckets[b, default: []].append(i) }
        }
    }

    private func buildMarkers() {
        markers = piece.markers.sorted { $0.time < $1.time }
        for (i, m) in markers.enumerated() {
            markerBuckets[bucket(m.time), default: []].append(i)
        }
    }

    private func bucket(_ t: Double) -> Int { Int((t / bucketSeconds).rounded(.down)) }

    private func bucketRange(_ start: Double, _ end: Double) -> ClosedRange<Int> {
        let a = bucket(start), b = bucket(end)
        return min(a, b)...max(a, b)
    }

    /// Indices of entries whose time range intersects [start, end], in draw order.
    public func entryIndices(from start: Double, to end: Double) -> [Int] {
        guard !entries.isEmpty, end >= start else { return [] }
        var seen = Set<Int>()
        var out: [Int] = []
        for b in bucketRange(start, end) {
            guard let idx = entryBuckets[b] else { continue }
            for i in idx where !seen.contains(i) {
                let e = entries[i]
                if e.endTime >= start && e.startTime <= end {
                    seen.insert(i)
                    out.append(i)
                }
            }
        }
        out.sort()
        return out
    }

    public func markerIndices(from start: Double, to end: Double) -> [Int] {
        guard !markers.isEmpty, end >= start else { return [] }
        var out: [Int] = []
        for b in bucketRange(start, end) {
            guard let idx = markerBuckets[b] else { continue }
            for i in idx where markers[i].time >= start && markers[i].time <= end { out.append(i) }
        }
        out.sort()
        return out
    }

    /// Sargam lines whose pitch falls inside the viewport.
    public func sargamLines(from low: Double, to high: Double) -> [SargamLine] {
        piece.sargamLines.filter { $0.logFreq >= low && $0.logFreq <= high }
    }
}
