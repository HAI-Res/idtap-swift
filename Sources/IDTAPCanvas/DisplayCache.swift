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

    // MARK: - Label layout

    /// What a label layout depends on: the zoom (points per second and per octave), which
    /// labels are shown, and their font sizes. Not the scroll position, so scrolling never
    /// re-arranges labels.
    public struct LabelLayoutKey: Hashable {
        public var pointsPerSecond: Double
        public var pointsPerOctave: Double
        public var sargam: Bool
        public var phonemes: Bool
        public var sargamSize: CGFloat
        public var phonemeSize: CGFloat
    }

    private var labelLayoutKey: LabelLayoutKey?
    private var labelOffsets: [Int: CGPoint] = [:]

    /// Offsets (points, y down) for text labels, by marker index, so that labels of nearby
    /// notes do not print on top of each other. Each label tries its usual place first, then a
    /// few alternatives above and below its note, and keeps the first that is clear of labels
    /// already placed (in time order). If none is clear it keeps its usual place, so no label
    /// is ever dropped. Computed over the whole piece once per zoom level and cached.
    public func labelOffsets(for key: LabelLayoutKey, measure: (String, CGFloat) -> CGFloat) -> [Int: CGPoint] {
        if key == labelLayoutKey { return labelOffsets }
        var out: [Int: CGPoint] = [:]
        var placed: [CGRect] = []     // recent label rects, in zoom space (points, y down)
        for (i, m) in markers.enumerated() {
            guard let text = m.text, !text.isEmpty, let lf = m.logFreq,
                  let (size, candidates) = Self.labelCandidates(for: m, key: key) else { continue }
            let anchor = CGPoint(x: m.time * key.pointsPerSecond, y: -lf * key.pointsPerOctave)
            let w = measure(text, size) + 2, h = size * 0.85
            func rect(_ o: CGPoint) -> CGRect {
                CGRect(x: anchor.x + o.x - w / 2, y: anchor.y + o.y - h / 2, width: w, height: h)
            }
            // Labels well to the left can no longer collide with this one or any later one.
            placed.removeAll { $0.maxX < anchor.x - 400 }
            let chosen = candidates.first { o in !placed.contains { $0.intersects(rect(o)) } } ?? candidates[0]
            out[i] = chosen
            placed.append(rect(chosen))
        }
        labelLayoutKey = key
        labelOffsets = out
        return out
    }

    /// A label's font size and its candidate offsets, usual place first; nil for markers that
    /// are not text labels or are hidden.
    static func labelCandidates(for m: DisplayMarker, key: LabelLayoutKey) -> (CGFloat, [CGPoint])? {
        switch m.kind {
        case .sargamLabel:
            guard key.sargam else { return nil }
            // renderSargam's six placements: 0 below, 1 above, 2 above-left, 3 below-left,
            // 4 above-right, 5 below-right (SVG offsets, y down).
            let places: [CGPoint] = [CGPoint(x: 0, y: 15), CGPoint(x: 0, y: -15), CGPoint(x: -5, y: -15),
                                     CGPoint(x: -5, y: 15), CGPoint(x: 5, y: -15), CGPoint(x: 5, y: 15)]
            let usual = min(max(m.position ?? 0, 0), places.count - 1)
            let order = [usual, 1, 0, 4, 5, 2, 3].reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
            return (key.sargamSize, order.map { places[$0] } + [CGPoint(x: 0, y: 29), CGPoint(x: 0, y: -29)])
        case .vowel, .consonant:
            guard key.phonemes else { return nil }
            return (key.phonemeSize, [CGPoint(x: 0, y: -14), CGPoint(x: 0, y: -29), CGPoint(x: 0, y: 16), CGPoint(x: 0, y: 31)])
        case .bol:
            guard key.phonemes else { return nil }
            return (key.sargamSize, [CGPoint(x: 0, y: -15), CGPoint(x: 0, y: -30), CGPoint(x: 0, y: 15)])
        default:
            return nil
        }
    }

    /// Sargam lines whose pitch falls inside the viewport.
    public func sargamLines(from low: Double, to high: Double) -> [SargamLine] {
        piece.sargamLines.filter { $0.logFreq >= low && $0.logFreq <= high }
    }
}
