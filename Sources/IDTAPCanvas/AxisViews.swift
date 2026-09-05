// TimeAxisView / PitchAxisView — siblings of the timeline that read the same Viewport.
//
// They are not inside the timeline and they do not observe it: whoever owns the viewport sets
// it on all three views in one pass, so the axes can never lag the picture by a frame. Same
// rules as the timeline: no scroll view, no implicit animations, synchronous drawing.

import CoreGraphics
import Foundation

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// mm:ss, or h:mm:ss past an hour.
public func idtapFormatTime(_ t: Double) -> String {
    let total = max(t, 0)
    let hours = Int(total) / 3600
    let minutes = (Int(total) % 3600) / 60
    let seconds = Int(total) % 60
    if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
    return String(format: "%d:%02d", minutes, seconds)
}

/// The tick step that gives roughly `target` labels across `span` seconds, from the set a
/// listener reads naturally (1, 2, 5, 10, 15, 30 s, then whole minutes).
public func idtapTimeTickStep(span: Double, target: Int = 8) -> Double {
    let candidates: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
    let ideal = span / Double(max(target, 1))
    return candidates.first { $0 >= ideal } ?? candidates.last!
}

public final class TimeAxisView: TimelinePlatformView {

    public var viewport = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: 6, logFreqMax: 11) {
        didSet { if viewport != oldValue { redraw() } }
    }
    public var style = CanvasStyle() { didSet { redraw() } }
    /// Section and phrase labels to place along the axis (the web app's XAxis phrase labels).
    public var labels: [DisplayMarker] = [] { didSet { redraw() } }
    public var onScrub: ((Double) -> Void)?

    #if canImport(AppKit)
    public override var isFlipped: Bool { true }
    #endif

    public override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        #if canImport(AppKit)
        wantsLayer = true
        layer?.actions = noImplicitActions
        #endif
    }

    public required init?(coder: NSCoder) { super.init(coder: coder) }

    public func redraw() {
        withoutImplicitAnimations {
            #if canImport(AppKit)
            setNeedsDisplay(bounds); displayIfNeeded()
            #else
            setNeedsDisplay()
            #endif
        }
    }

    #if canImport(AppKit)
    public override func draw(_ dirtyRect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawAxis(in: ctx, flipped: true)
    }

    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onScrub?(viewport.time(forX: p.x, in: bounds))
    }
    #else
    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        drawAxis(in: ctx, flipped: true)
    }
    #endif

    /// Public so the snapshot test can draw an axis into its own bitmap.
    public func drawAxis(in ctx: CGContext, flipped: Bool, rect: CGRect? = nil) {
        let r = rect ?? bounds
        var renderer = TimelineRenderer(style: style, flipped: flipped)
        renderer.style = style
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: r.maxY + r.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.setFillColor(style.background)
        ctx.fill(r)
        ctx.setStrokeColor(style.axisColor)
        ctx.setLineWidth(1)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: r.minX, y: r.minY + 0.5))
        ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY + 0.5))
        ctx.strokePath()

        let step = idtapTimeTickStep(span: viewport.timeSpan)
        var t = (viewport.timeStart / step).rounded(.down) * step
        while t <= viewport.timeEnd {
            if t >= viewport.timeStart {
                let x = (viewport.x(forTime: t, in: r)).rounded() + 0.5
                ctx.beginPath()
                ctx.move(to: CGPoint(x: x, y: r.minY))
                ctx.addLine(to: CGPoint(x: x, y: r.minY + 5))
                ctx.strokePath()
                renderer.drawText(idtapFormatTime(t), in: ctx,
                                  at: CGPoint(x: x, y: r.minY + 6 + style.axisFontSize),
                                  size: style.axisFontSize, color: style.axisColor, anchor: .centerBaseline)
            }
            t += step
        }
        for label in labels where viewport.containsTime(label.time) {
            guard let text = label.text, !text.isEmpty else { continue }
            renderer.drawText(text, in: ctx,
                              at: CGPoint(x: viewport.x(forTime: label.time, in: r) + 3, y: r.maxY - 3),
                              size: style.axisFontSize, color: style.labelColor, anchor: .leftBaseline)
        }
        ctx.restoreGState()
    }
}

public final class PitchAxisView: TimelinePlatformView {

    public var viewport = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: 6, logFreqMax: 11) {
        didSet { if viewport != oldValue { redraw() } }
    }
    public var style = CanvasStyle() { didSet { redraw() } }
    /// Sargam lines from the piece; when empty the axis falls back to octave ticks in Hz.
    public var sargamLines: [SargamLine] = [] { didSet { redraw() } }

    #if canImport(AppKit)
    public override var isFlipped: Bool { true }
    #endif

    public override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        #if canImport(AppKit)
        wantsLayer = true
        layer?.actions = noImplicitActions
        #endif
    }

    public required init?(coder: NSCoder) { super.init(coder: coder) }

    public func redraw() {
        withoutImplicitAnimations {
            #if canImport(AppKit)
            setNeedsDisplay(bounds); displayIfNeeded()
            #else
            setNeedsDisplay()
            #endif
        }
    }

    #if canImport(AppKit)
    public override func draw(_ dirtyRect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawAxis(in: ctx, flipped: true)
    }
    #else
    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        drawAxis(in: ctx, flipped: true)
    }
    #endif

    public func drawAxis(in ctx: CGContext, flipped: Bool, rect: CGRect? = nil) {
        let r = rect ?? bounds
        var renderer = TimelineRenderer(style: style, flipped: flipped)
        renderer.style = style
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: r.maxY + r.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.setFillColor(style.background)
        ctx.fill(r)
        ctx.setStrokeColor(style.axisColor)
        ctx.setLineWidth(1)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: r.maxX - 0.5, y: r.minY))
        ctx.addLine(to: CGPoint(x: r.maxX - 0.5, y: r.maxY))
        ctx.strokePath()

        let entries: [(Double, String, Int)]
        if sargamLines.isEmpty {
            // Octaves of A, labelled in Hz: something to read before a piece is loaded.
            var out: [(Double, String, Int)] = []
            var lf = (viewport.logFreqMin).rounded(.down)
            while lf <= viewport.logFreqMax {
                out.append((lf, String(format: "%.0f Hz", pow(2, lf)), 0))
                lf += 1
            }
            entries = out
        } else {
            entries = sargamLines
                .filter { $0.logFreq >= viewport.logFreqMin && $0.logFreq <= viewport.logFreqMax }
                .map { ($0.logFreq, $0.label, $0.rank) }
        }
        // One label per row of the axis: where several degrees fall within a label's height,
        // the strongest (sa, then pa) wins rather than whichever came first.
        let cellHeight = style.axisFontSize + 2
        var byCell: [Int: (Double, String, Int)] = [:]
        for entry in entries {
            let y = viewport.y(forLogFreq: entry.0, in: r)
            let cell = Int((y / cellHeight).rounded(.down))
            if let existing = byCell[cell], existing.2 <= entry.2 { continue }
            byCell[cell] = entry
        }
        for (lf, label, _) in byCell.values.sorted(by: { $0.0 > $1.0 }) {
            let y = viewport.y(forLogFreq: lf, in: r)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: r.maxX - 5, y: y.rounded() + 0.5))
            ctx.addLine(to: CGPoint(x: r.maxX, y: y.rounded() + 0.5))
            ctx.strokePath()
            renderer.drawText(label, in: ctx, at: CGPoint(x: r.maxX - 7, y: y + style.axisFontSize / 3),
                              size: style.axisFontSize, color: style.axisColor, anchor: .rightBaseline)
        }
        ctx.restoreGState()
    }
}
