// Hit testing — the Mac/iPad equivalent of the web app's invisible 10 px "trajShadow" path.
//
// Cheap rejection by bounds first, then an exact stroked-path containment test on the few
// candidates left, topmost (last drawn) first.

import CoreGraphics
import Foundation

public struct TimelineHit {
    public enum Target {
        case trajectory(DisplayTrajectory)
        case marker(DisplayMarker)
    }
    public var target: Target
    /// Where the click landed, in viewport units.
    public var time: Double
    public var logFreq: Double
}

public struct TimelineHitTester {
    public var hitWidth: CGFloat
    public var markerRadius: CGFloat
    /// Tracks hidden on screen cannot be hit.
    public var hiddenTracks: Set<Int>
    /// When set, only this track can be hit (the others are drawn faded).
    public var activeTrack: Int? = nil

    public init(hitWidth: CGFloat = 10, markerRadius: CGFloat = 8, hiddenTracks: Set<Int> = []) {
        self.hitWidth = hitWidth
        self.markerRadius = markerRadius
        self.hiddenTracks = hiddenTracks
    }

    public func trajectory(at point: CGPoint, in rect: CGRect, viewport: Viewport,
                           cache: DisplayCache) -> DisplayTrajectory? {
        // Widen the query by the hit width so a click just off the end of a curve still lands.
        let slopTime = Double(hitWidth / 2) * viewport.secondsPerPoint(in: rect)
        let indices = cache.entryIndices(from: viewport.timeStart - slopTime, to: viewport.timeEnd + slopTime)
        var transform = viewport.affineTransform(in: rect)
        for i in indices.reversed() {
            let entry = cache.entries[i]
            if hiddenTracks.contains(entry.trajectory.track) { continue }
            if let activeTrack, entry.trajectory.track != activeTrack { continue }
            let screenBounds = entry.bounds.applying(transform).insetBy(dx: -hitWidth, dy: -hitWidth)
            guard screenBounds.contains(point) else { continue }
            guard let screenPath = entry.path.copy(using: &transform) else { continue }
            let stroked = screenPath.copy(strokingWithWidth: hitWidth, lineCap: .round,
                                          lineJoin: .round, miterLimit: 10)
            if stroked.contains(point) { return entry.trajectory }
        }
        return nil
    }

    public func marker(at point: CGPoint, in rect: CGRect, viewport: Viewport,
                       cache: DisplayCache) -> DisplayMarker? {
        let slopTime = Double(markerRadius) * viewport.secondsPerPoint(in: rect)
        let time = viewport.time(forX: point.x, in: rect)
        let indices = cache.markerIndices(from: time - slopTime, to: time + slopTime)
        var best: (DisplayMarker, CGFloat)?
        for i in indices {
            let m = cache.markers[i]
            if m.belongsToTrack, hiddenTracks.contains(m.layer) { continue }
            if let activeTrack, m.belongsToTrack, m.layer != activeTrack { continue }
            let x = viewport.x(forTime: m.time, in: rect)
            let y = m.logFreq.map { viewport.y(forLogFreq: $0, in: rect) } ?? point.y
            let d = hypot(x - point.x, y - point.y)
            if d <= markerRadius, best == nil || d < best!.1 { best = (m, d) }
        }
        return best?.0
    }

    /// The syllable under a point: its diamond on the curve (within `markerRadius`), or, in the
    /// line `laneHeight` tall along the bottom of `rect`, its box: from its start to the next
    /// syllable's start, at most 400 pt, as the lane is drawn.
    public func syllable(at point: CGPoint, in rect: CGRect, viewport: Viewport, cache: DisplayCache,
                         laneHeight: CGFloat) -> DisplayMarker? {
        func clickable(_ m: DisplayMarker) -> Bool {
            m.kind == .syllable && !hiddenTracks.contains(m.layer) && (activeTrack.map { $0 == m.layer } ?? true)
        }
        let perPoint = viewport.secondsPerPoint(in: rect)
        let time = viewport.time(forX: point.x, in: rect)
        if laneHeight > 0, point.y >= rect.maxY - laneHeight {
            let indices = cache.markerIndices(from: time - 400 * perPoint, to: time)
            return indices.map { cache.markers[$0] }.filter { clickable($0) && $0.time <= time }.max { $0.time < $1.time }
        }
        let slop = Double(markerRadius) * perPoint
        var best: (DisplayMarker, CGFloat)?
        for i in cache.markerIndices(from: time - slop, to: time + slop) {
            let m = cache.markers[i]
            guard clickable(m), let lf = m.logFreq else { continue }
            let d = hypot(viewport.x(forTime: m.time, in: rect) - point.x, viewport.y(forLogFreq: lf, in: rect) - point.y)
            if d <= markerRadius, best == nil || d < best!.1 { best = (m, d) }
        }
        return best?.0
    }

    /// Trajectory first (it is what the eye is on), then a nearby marker.
    public func hit(at point: CGPoint, in rect: CGRect, viewport: Viewport,
                    cache: DisplayCache) -> TimelineHit? {
        let time = viewport.time(forX: point.x, in: rect)
        let logFreq = viewport.logFreq(forY: point.y, in: rect)
        if let t = trajectory(at: point, in: rect, viewport: viewport, cache: cache) {
            return TimelineHit(target: .trajectory(t), time: time, logFreq: logFreq)
        }
        if let m = marker(at: point, in: rect, viewport: viewport, cache: cache) {
            return TimelineHit(target: .marker(m), time: time, logFreq: logFreq)
        }
        return nil
    }
}
