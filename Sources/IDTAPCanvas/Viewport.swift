// Viewport math — the only coordinate authority in IDTAPCanvas.
//
// The viewport is a rectangle in (musical time in seconds) × (log2 Hz). Views map it onto
// their bounds with a TOP-LEFT origin and y growing downward, so `logFreqMax` is at the top
// exactly like the web app's `yScale.domain([logMax, logMin])`. `TimelineView` sets
// `isFlipped = true` on macOS so the two platforms share one convention; a bottom-left-origin
// CGContext (an offscreen bitmap, say) must flip itself before drawing.
//
// Everything here is value semantics and pure: scrolling and zooming return a new Viewport.
// The view applies the result inside a disabled-actions CATransaction. No animation, no
// interpolation between viewports — see PLAN.md non-negotiable 2.

import CoreGraphics
import Foundation

/// Bounds a viewport may not leave. `duration` is the piece/recording length; the log-frequency
/// range is the drawable pitch range (by default the spectrogram's log2(75)…log2(2400)).
public struct ViewportLimits: Equatable, Sendable {
    public var duration: Double
    public var logFreqMin: Double
    public var logFreqMax: Double
    /// Smallest and largest visible time span, in seconds.
    public var minTimeSpan: Double
    public var maxTimeSpan: Double
    /// Smallest and largest visible pitch span, in log2 Hz (1.0 == one octave).
    public var minLogFreqSpan: Double
    public var maxLogFreqSpan: Double

    public init(duration: Double,
                logFreqMin: Double = 6.2288186904958804,   // log2(75)
                logFreqMax: Double = 11.228818690495881,   // log2(2400)
                minTimeSpan: Double = 0.25,
                maxTimeSpan: Double = .infinity,
                minLogFreqSpan: Double = 1.0 / 12.0,
                maxLogFreqSpan: Double = .infinity) {
        self.duration = duration
        self.logFreqMin = logFreqMin
        self.logFreqMax = logFreqMax
        self.minTimeSpan = minTimeSpan
        self.maxTimeSpan = maxTimeSpan
        self.minLogFreqSpan = minLogFreqSpan
        self.maxLogFreqSpan = maxLogFreqSpan
    }

    public var logFreqSpan: Double { logFreqMax - logFreqMin }
}

public extension Viewport {

    // MARK: - Scalar mapping

    /// x in `rect` for a musical time.
    func x(forTime t: Double, in rect: CGRect) -> CGFloat {
        guard timeSpan > 0 else { return rect.minX }
        return rect.minX + CGFloat((t - timeStart) / timeSpan) * rect.width
    }

    /// Musical time at an x in `rect`.
    func time(forX x: CGFloat, in rect: CGRect) -> Double {
        guard rect.width > 0 else { return timeStart }
        return timeStart + Double((x - rect.minX) / rect.width) * timeSpan
    }

    /// y in `rect` for a log2 frequency, top-left origin, y downward (logFreqMax at the top).
    func y(forLogFreq lf: Double, in rect: CGRect) -> CGFloat {
        guard logFreqSpan > 0 else { return rect.minY }
        return rect.minY + CGFloat((logFreqMax - lf) / logFreqSpan) * rect.height
    }

    /// log2 frequency at a y in `rect`.
    func logFreq(forY y: CGFloat, in rect: CGRect) -> Double {
        guard rect.height > 0 else { return logFreqMax }
        return logFreqMax - Double((y - rect.minY) / rect.height) * logFreqSpan
    }

    func point(time t: Double, logFreq lf: Double, in rect: CGRect) -> CGPoint {
        CGPoint(x: x(forTime: t, in: rect), y: y(forLogFreq: lf, in: rect))
    }

    /// Seconds per point and log2-Hz per point — used for level-of-detail decisions.
    func secondsPerPoint(in rect: CGRect) -> Double { rect.width > 0 ? timeSpan / Double(rect.width) : 0 }
    func logFreqPerPoint(in rect: CGRect) -> Double { rect.height > 0 ? logFreqSpan / Double(rect.height) : 0 }

    /// The affine transform taking (seconds, log2 Hz) to points in `rect`. Cached trajectory
    /// paths are built once in viewport space and drawn through this.
    func affineTransform(in rect: CGRect) -> CGAffineTransform {
        let sx = timeSpan > 0 ? rect.width / CGFloat(timeSpan) : 0
        let sy = logFreqSpan > 0 ? rect.height / CGFloat(logFreqSpan) : 0
        // (t, lf) -> (minX + (t - t0) * sx, minY + (lfMax - lf) * sy)
        return CGAffineTransform(a: sx, b: 0, c: 0, d: -sy,
                                 tx: rect.minX - CGFloat(timeStart) * sx,
                                 ty: rect.minY + CGFloat(logFreqMax) * sy)
    }

    // MARK: - Predicates

    func containsTime(_ t: Double) -> Bool { t >= timeStart && t <= timeEnd }

    func intersectsTimeRange(_ start: Double, _ end: Double) -> Bool {
        end >= timeStart && start <= timeEnd
    }

    // MARK: - Quantised navigation

    /// Move horizontally by a fraction of the visible span (the web app's
    /// `horizontalMoveGraph`, default 0.85), clamped so the viewport stays inside
    /// [0, duration] when it fits and pinned to [0, span] when it does not.
    func scrolled(byFraction f: Double, limits: ViewportLimits) -> Viewport {
        shifted(byTime: f * timeSpan, limits: limits)
    }

    func shifted(byTime dt: Double, limits: ViewportLimits) -> Viewport {
        var v = self
        let span = timeSpan
        var start = timeStart + dt
        if span >= limits.duration {
            start = 0                       // whole piece visible: pin to the beginning
        } else {
            start = min(max(start, 0), limits.duration - span)
        }
        v.timeStart = start
        v.timeEnd = start + span
        return v
    }

    /// Move vertically by a fraction of the visible pitch span, clamped to the limits' range.
    func scrolledVertically(byFraction f: Double, limits: ViewportLimits) -> Viewport {
        shifted(byLogFreq: f * logFreqSpan, limits: limits)
    }

    func shifted(byLogFreq dlf: Double, limits: ViewportLimits) -> Viewport {
        var v = self
        let span = logFreqSpan
        var lo = logFreqMin + dlf
        if span >= limits.logFreqSpan {
            lo = limits.logFreqMin
        } else {
            lo = min(max(lo, limits.logFreqMin), limits.logFreqMax - span)
        }
        v.logFreqMin = lo
        v.logFreqMax = lo + span
        return v
    }

    /// Zoom time by `factor` (>1 zooms out, <1 zooms in) keeping `anchor` seconds at the same
    /// x. Clamped to the limits' span range and then re-clamped into [0, duration].
    func zoomedTime(byFactor factor: Double, around anchor: Double, limits: ViewportLimits) -> Viewport {
        guard factor > 0, timeSpan > 0 else { return self }
        let maxSpan = min(limits.maxTimeSpan, max(limits.duration, limits.minTimeSpan))
        let newSpan = min(max(timeSpan * factor, limits.minTimeSpan), maxSpan)
        let rel = (anchor - timeStart) / timeSpan          // 0…1 position of the anchor
        var v = self
        v.timeStart = anchor - rel * newSpan
        v.timeEnd = v.timeStart + newSpan
        return v.shifted(byTime: 0, limits: limits)
    }

    /// Zoom pitch by `factor` keeping `anchor` (log2 Hz) at the same y.
    func zoomedLogFreq(byFactor factor: Double, around anchor: Double, limits: ViewportLimits) -> Viewport {
        guard factor > 0, logFreqSpan > 0 else { return self }
        let maxSpan = min(limits.maxLogFreqSpan, max(limits.logFreqSpan, limits.minLogFreqSpan))
        let newSpan = min(max(logFreqSpan * factor, limits.minLogFreqSpan), maxSpan)
        let rel = (anchor - logFreqMin) / logFreqSpan
        var v = self
        v.logFreqMin = anchor - rel * newSpan
        v.logFreqMax = v.logFreqMin + newSpan
        return v.shifted(byLogFreq: 0, limits: limits)
    }

    /// Put `t` in the middle of the visible span (clamped). Used by `centerOn(time:)` and by
    /// follow-the-playhead, which only fires when the playhead leaves the window.
    func centered(onTime t: Double, limits: ViewportLimits) -> Viewport {
        shifted(byTime: t - (timeStart + timeSpan / 2), limits: limits)
    }

    func centered(onLogFreq lf: Double, limits: ViewportLimits) -> Viewport {
        shifted(byLogFreq: lf - (logFreqMin + logFreqSpan / 2), limits: limits)
    }

    /// Clamp an arbitrary viewport into the limits without changing its spans.
    func clamped(to limits: ViewportLimits) -> Viewport {
        shifted(byTime: 0, limits: limits).shifted(byLogFreq: 0, limits: limits)
    }
}
