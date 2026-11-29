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

/// mm:ss, or h:mm:ss past an hour; `fractionDigits` adds tenths or hundredths (0:01.5).
public func idtapFormatTime(_ t: Double, fractionDigits: Int = 0) -> String {
    let d = max(0, min(fractionDigits, 3))
    let scale = Int(pow(10, Double(d)).rounded())
    // Round once, in the smallest unit shown, so 59.96 s reads 1:00.0, not 0:60.0.
    let units = Int((max(t, 0) * Double(scale)).rounded(d == 0 ? .down : .toNearestOrAwayFromZero))
    let whole = units / scale, frac = units % scale
    let hours = whole / 3600, minutes = (whole % 3600) / 60, seconds = whole % 60
    var out = hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    if d > 0 { out += "." + String(format: "%0\(d)d", frac) }
    return out
}

/// The decimals a tick step needs so neighbouring labels differ: 0.5 s → 1, 0.25 s → 2.
public func idtapTimeTickFractionDigits(step: Double) -> Int {
    guard step < 1 else { return 0 }
    for d in 1...3 where abs((step * pow(10, Double(d))).rounded() - step * pow(10, Double(d))) < 1e-9 { return d }
    return 3
}

/// The tick step that gives roughly `target` labels across `span` seconds, from the set a
/// listener reads naturally (1, 2, 5, 10, 15, 30 s, then whole minutes).
public func idtapTimeTickStep(span: Double, target: Int = 8) -> Double {
    let candidates: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
    let ideal = span / Double(max(target, 1))
    return candidates.first { $0 >= ideal } ?? candidates.last!
}

/// The ticks the time axis draws: (musical time, label). `timeOffset` is added to the label
/// only — an excerpt starts at musical time 0 but at, say, 8:32 of the recording, and the
/// listener wants to read the recording's clock while everything else keeps working in
/// excerpt time.
public func idtapTimeAxisTicks(viewport: Viewport, timeOffset: Double = 0,
                               target: Int = 8) -> [(time: Double, label: String)] {
    guard viewport.timeSpan > 0 else { return [] }
    let step = idtapTimeTickStep(span: viewport.timeSpan, target: target)
    let digits = idtapTimeTickFractionDigits(step: step)
    var out: [(Double, String)] = []
    var t = (viewport.timeStart / step).rounded(.down) * step
    while t <= viewport.timeEnd + step * 1e-9 {
        if t >= viewport.timeStart - step * 1e-9 {
            // Snap away the accumulated floating-point crumbs so 0:40 does not print as 0:39.
            let snapped = (t / step).rounded() * step
            out.append((snapped, idtapFormatTime(snapped + timeOffset, fractionDigits: digits)))
        }
        t += step
    }
    return out
}

/// One tick of the ruler in Meter mode: a pulse of a meter, `level` deep (0 starts a cycle,
/// 1 is a beat, 2… subdivide it), labelled as bar.beat ("3", "3.2").
public struct MeterRulerTick: Equatable, Sendable {
    public var time: Double
    public var level: Int
    public var label: String
    public init(time: Double, level: Int, label: String) { self.time = time; self.level = level; self.label = label }
}

/// Which meter ticks the ruler draws and labels across `rect`: a level is drawn when its ticks
/// are at least 4 pt apart; labels go cycles first, then beats, then subdivisions (only when
/// they are 44 pt apart), each only where it clears the labels already placed.
public func idtapMeterRulerLayout(_ ticks: [MeterRulerTick], viewport: Viewport, rect: CGRect,
                                  textWidth: (String) -> CGFloat) -> [(tick: MeterRulerTick, x: CGFloat, labelled: Bool)] {
    let shown = ticks.filter { viewport.containsTime($0.time) }
    var byLevel: [Int: [CGFloat]] = [:]
    for t in shown { byLevel[t.level, default: []].append(viewport.x(forTime: t.time, in: rect)) }
    var drawn: Set<Int> = [], namable: Set<Int> = []
    for (level, xs) in byLevel {
        let sorted = xs.sorted()
        let gaps = zip(sorted.dropFirst(), sorted).map { $0 - $1 }
        // A lone tick of its level is drawn; otherwise the typical gap decides.
        let typical = gaps.isEmpty ? .infinity : gaps.sorted()[gaps.count / 2]
        if typical >= 4 { drawn.insert(level) }
        // Subdivisions are named ("3.2.2") only with room to spare, so they never crowd a cycle.
        if level < 2 || typical >= 44 { namable.insert(level) }
    }
    var placed: [ClosedRange<CGFloat>] = []
    var labelled: Set<Int> = []
    let order = shown.indices.sorted { (shown[$0].level, shown[$0].time) < (shown[$1].level, shown[$1].time) }
    for i in order where drawn.contains(shown[i].level) && namable.contains(shown[i].level) {
        let x = viewport.x(forTime: shown[i].time, in: rect).rounded() + 0.5
        let span = (x + 1)...(x + 5 + textWidth(shown[i].label))
        guard span.upperBound <= rect.maxX, !placed.contains(where: { $0.overlaps(span) }) else { continue }
        placed.append(span)
        labelled.insert(i)
    }
    return shown.indices.filter { drawn.contains(shown[$0].level) }.map { i in
        (shown[i], viewport.x(forTime: shown[i].time, in: rect).rounded() + 0.5, labelled.contains(i))
    }
}

public final class TimeAxisView: TimelinePlatformView {

    public var viewport = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: 6, logFreqMax: 11) {
        didSet { if viewport != oldValue { redraw() } }
    }
    public var style = CanvasStyle() { didSet { redraw() } }
    /// Section and phrase labels to place along the axis (the web app's XAxis phrase labels).
    public var labels: [DisplayMarker] = [] { didSet { redraw() } }
    /// XAxis.vue's phrase row: the start time of every phrase of one track, drawn as a tan band
    /// under the ticks with "Phrase N" centred in each phrase. Nil hides the row.
    public var phraseStarts: [Double]? { didSet { if phraseStarts != oldValue { redraw() } } }
    /// Where the last phrase ends (the piece's duration).
    public var phrasesEnd: Double = 0 { didSet { if phrasesEnd != oldValue { redraw() } } }
    /// The track's colour, for the division lines in the phrase row.
    public var phraseDivisionColor: CGColor = .idtapHex("#204580") { didSet { redraw() } }
    public var phraseRowColor: CGColor = .idtapHex("#c4b18b")
    /// Added to the tick labels only: the excerpt's start in the original recording, so the
    /// axis can show "real time" while the viewport stays in excerpt time. Ticks, the playhead
    /// and every callback keep using musical time.
    public var timeOffset: Double = 0 { didSet { if timeOffset != oldValue { redraw() } } }
    /// Meter mode: the ruler counts cycles and beats at these pulses instead of seconds.
    public var meterTicks: [MeterRulerTick]? { didSet { if meterTicks != oldValue { redraw() } } }
    /// The Mac look's ruler, after Logic's: dark, each label just right of a full-height tick,
    /// minor ticks between, the loop region as a cycle bar across the top (yellow while the
    /// loop is on, grey while it is off) and the playhead's head. False keeps the web's axis.
    public var macRuler = false { didSet { if macRuler != oldValue { redraw() } } }
    /// The Mac ruler in light mode: light greys with dark labels.
    public var rulerLight = false { didSet { if rulerLight != oldValue { redraw() } } }
    /// Where the playhead is, for the Mac ruler's playhead head (nil: none drawn).
    public var playheadTime: Double? { didSet { if playheadTime != oldValue { redraw() } } }
    /// Whether the loop is on: the Mac ruler draws the cycle bar yellow, else grey.
    public var regionActive = false { didSet { if regionActive != oldValue { redraw() } } }
    /// Right-click: the menu for a time (time, and how many seconds 6 pt spans, for "near a
    /// division" tests). Nil or empty: no menu.
    public var onContextMenu: ((Double, Double) -> [ContextMenuItem])?
    /// When set, a click in the phrase row calls this (phrase mode: add a division there)
    /// instead of scrubbing or starting a region.
    public var onPhraseRowClick: ((Double) -> Void)?
    /// A click without a drag scrubs; a drag selects a region.
    public var onScrub: ((Double) -> Void)?
    /// The loop / speed region, drawn as a band across the axis.
    public var region: (Double, Double)? {
        didSet { if !idtapRegionsEqual(region, oldValue) { redraw() } }
    }
    /// Reported on release: the dragged region, or nil when the press did not move (cleared).
    public var onRegionChange: (((Double, Double)?) -> Void)?
    private var regionDragStart: CGPoint?
    private var pendingRegion: (Double, Double)?
    /// Either edge of the region can be dragged from the axis, with the same
    /// ghost-until-release rule as the timeline. 12 pt each side, so the cycle bar's ends are
    /// easy to catch; the pointer turns into the resize arrows there.
    public var regionEdgeGrabWidth: CGFloat = 12
    public var touchRegionEdgeGrabWidth: CGFloat = 22
    private var draggingEdge: TimelineView.RegionEdge?
    private var edgeGhost: Double?

    public var usesTouchTargets: Bool {
        #if canImport(UIKit)
        return true
        #else
        return false
        #endif
    }

    public var effectiveRegionEdgeGrab: CGFloat {
        idtapRegionEdgeGrab(pointerWidth: regionEdgeGrabWidth, touchWidth: touchRegionEdgeGrabWidth,
                            isTouch: usesTouchTargets)
    }

    /// The region edge near `point`, if any. The nearer edge wins.
    public func regionEdge(at point: CGPoint) -> TimelineView.RegionEdge? {
        guard let region, onRegionChange != nil else { return nil }
        let lowerX = viewport.x(forTime: min(region.0, region.1), in: bounds)
        let upperX = viewport.x(forTime: max(region.0, region.1), in: bounds)
        let dLower = abs(point.x - lowerX), dUpper = abs(point.x - upperX)
        guard min(dLower, dUpper) <= effectiveRegionEdgeGrab else { return nil }
        return dLower <= dUpper ? .lower : .upper
    }

    /// Applies an edge move made from the axis. Dragging one edge past the other swaps them.
    func finishEdgeDrag(_ edge: TimelineView.RegionEdge, toX: CGFloat, cancelled: Bool = false) {
        defer { redraw() }
        guard let current = region, !cancelled else { return }
        let lower = min(current.0, current.1), upper = max(current.0, current.1)
        let t = viewport.time(forX: toX, in: bounds)
        let moved = edge == .lower ? (t, upper) : (lower, t)
        let normalised = (min(moved.0, moved.1), max(moved.0, moved.1))
        guard abs(normalised.0 - lower) > 1e-9 || abs(normalised.1 - upper) > 1e-9 else { return }
        region = normalised
        onRegionChange?(normalised)
    }

    #if canImport(AppKit)
    public override var isFlipped: Bool { true }
    #endif

    public override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        #if canImport(AppKit)
        wantsLayer = true
        layer?.actions = noImplicitActions
        // Since macOS 14 a view draws past its edges unless told not to; the keyboard's top
        // black key spilled over the zoom corner and the editor bar.
        clipsToBounds = true
        #else
        // Touch: a drag along the axis selects a region, a tap scrubs.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleAxisPan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleAxisTap(_:))))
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

    #if canImport(UIKit)
    @objc private func handleAxisPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        if draggingEdge != nil || (g.state == .began && regionEdge(at: p) != nil) {
            switch g.state {
            case .began:
                draggingEdge = regionEdge(at: p)
                edgeGhost = viewport.time(forX: p.x, in: bounds)
                redraw()
            case .changed:
                edgeGhost = viewport.time(forX: p.x, in: bounds)
                redraw()
            case .ended, .cancelled, .failed:
                let edge = draggingEdge
                draggingEdge = nil
                edgeGhost = nil
                if let edge { finishEdgeDrag(edge, toX: p.x, cancelled: g.state != .ended) }
            default:
                break
            }
            return
        }
        switch g.state {
        case .began:
            regionDragStart = p
            let t = viewport.time(forX: p.x, in: bounds)
            pendingRegion = (t, t)
            redraw()
        case .changed:
            guard let start = regionDragStart else { return }
            pendingRegion = (viewport.time(forX: start.x, in: bounds), viewport.time(forX: p.x, in: bounds))
            redraw()
        case .ended, .cancelled, .failed:
            guard let start = regionDragStart else { return }
            regionDragStart = nil
            pendingRegion = nil
            finishRegionDrag(fromX: start.x, toX: p.x, cancelled: g.state != .ended)
        default:
            break
        }
    }

    @objc private func handleAxisTap(_ g: UITapGestureRecognizer) {
        onScrub?(viewport.time(forX: g.location(in: self).x, in: bounds))
    }
    #endif

    #if canImport(AppKit)
    public override func draw(_ dirtyRect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        drawAxis(in: ctx, flipped: true)
        CanvasPerf.axes.add(since: t0)
    }

    /// The lower half of the axis, where the phrases are named (nil without a phrase row).
    public var phraseRowRect: CGRect? {
        guard phraseStarts?.isEmpty == false else { return nil }
        return CGRect(x: bounds.minX, y: bounds.midY, width: bounds.width, height: bounds.height / 2)
    }

    #if canImport(AppKit)
    private let menuTarget = ContextMenuTarget()

    private func buildMenu(_ items: [ContextMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if item.isSeparator { menu.addItem(.separator()); continue }
            let mi = NSMenuItem(title: item.title, action: #selector(ContextMenuTarget.fire(_:)), keyEquivalent: "")
            mi.target = menuTarget
            mi.isEnabled = item.isEnabled
            mi.state = item.isChecked ? .on : .off
            mi.representedObject = ContextMenuTarget.Box(item.action)
            if let children = item.children { mi.submenu = buildMenu(children); mi.action = nil }
            menu.addItem(mi)
        }
        return menu
    }

    /// The items a right-click at `point` would show (the tests read them without a menu).
    public func contextMenuItems(at point: CGPoint) -> [ContextMenuItem] {
        guard let onContextMenu, bounds.width > 0 else { return [] }
        return onContextMenu(viewport.time(forX: point.x, in: bounds), 6 * viewport.timeSpan / Double(bounds.width))
    }

    public override func rightMouseDown(with event: NSEvent) {
        let items = contextMenuItems(at: convert(event.locationInWindow, from: nil))
        guard !items.isEmpty else { return super.rightMouseDown(with: event) }
        NSMenu.popUpContextMenu(buildMenu(items), with: event, for: self)
    }
    #endif

    // The resize arrows over a region edge, so you can see where to grab.
    private var edgeTracking: NSTrackingArea?
    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let edgeTracking { removeTrackingArea(edgeTracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        edgeTracking = t
    }

    private var showingResizeCursor = false
    private func updateEdgeCursor(at p: CGPoint?) {
        let onEdge = draggingEdge != nil || (p.map { regionEdge(at: $0) != nil && !(phraseRowRect?.contains($0) ?? false) } ?? false)
        if onEdge { NSCursor.resizeLeftRight.set() }
        else if showingResizeCursor { NSCursor.arrow.set() }
        showingResizeCursor = onEdge
    }

    public override func mouseMoved(with event: NSEvent) {
        updateEdgeCursor(at: convert(event.locationInWindow, from: nil))
    }

    public override func mouseExited(with event: NSEvent) {
        if draggingEdge == nil { updateEdgeCursor(at: nil) }
    }

    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let onPhraseRowClick, let row = phraseRowRect, row.contains(p) {
            onPhraseRowClick(viewport.time(forX: p.x, in: bounds))
            return
        }
        guard onRegionChange != nil else {
            onScrub?(viewport.time(forX: p.x, in: bounds))
            return
        }
        if let edge = regionEdge(at: p) {
            draggingEdge = edge
            edgeGhost = viewport.time(forX: p.x, in: bounds)
            updateEdgeCursor(at: p)
            redraw()
            return
        }
        regionDragStart = p
        let t = viewport.time(forX: p.x, in: bounds)
        pendingRegion = (t, t)
        redraw()
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if draggingEdge != nil {
            edgeGhost = viewport.time(forX: point.x, in: bounds)
            redraw()
            return
        }
        guard let start = regionDragStart else { return }
        let p = point
        pendingRegion = (viewport.time(forX: start.x, in: bounds), viewport.time(forX: p.x, in: bounds))
        redraw()
    }

    public override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let edge = draggingEdge {
            draggingEdge = nil
            edgeGhost = nil
            finishEdgeDrag(edge, toX: point.x)
            updateEdgeCursor(at: point)
            return
        }
        guard let start = regionDragStart else { return }
        let p = point
        regionDragStart = nil
        pendingRegion = nil
        finishRegionDrag(fromX: start.x, toX: p.x)
    }
    #else
    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        drawAxis(in: ctx, flipped: true)
    }
    #endif

    /// Public so the snapshot test can draw an axis into its own bitmap.
    /// A press that did not travel is a scrub; a real drag is a region. Internal so both the
    /// mouse and the touch paths end the same way.
    func finishRegionDrag(fromX: CGFloat, toX: CGFloat, cancelled: Bool = false) {
        defer { redraw() }
        guard !cancelled else { return }
        if abs(toX - fromX) < 3 {
            onScrub?(viewport.time(forX: fromX, in: bounds))
            region = nil
            onRegionChange?(nil)
            return
        }
        let a = viewport.time(forX: fromX, in: bounds)
        let b = viewport.time(forX: toX, in: bounds)
        let r = (min(a, b), max(a, b))
        region = r
        onRegionChange?(r)
    }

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
        if macRuler {
            drawMacRuler(in: ctx, rect: r, renderer: renderer)
            ctx.restoreGState()
            return
        }
        ctx.setFillColor(style.background)
        ctx.fill(r)
        ctx.setStrokeColor(style.axisColor)
        ctx.setLineWidth(1)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: r.minX, y: r.minY + 0.5))
        ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY + 0.5))
        ctx.strokePath()

        if let shown = pendingRegion ?? region {
            let range = min(shown.0, shown.1)...max(shown.0, shown.1)
            renderer.drawRegion(in: ctx, rect: r, viewport: viewport, region: range, alreadyFlipped: true)
            if onRegionChange != nil {
                renderer.drawRegionGrips(in: ctx, rect: r, viewport: viewport, region: range,
                                         gripLength: max(r.height / 3, 6))
            }
        }
        if let ghost = edgeGhost {
            renderer.drawRegionEdgeGhost(in: ctx, rect: r, viewport: viewport, time: ghost)
        }
        if let starts = phraseStarts, !starts.isEmpty {
            let row = CGRect(x: r.minX, y: r.midY, width: r.width, height: r.height / 2)
            ctx.setFillColor(phraseRowColor)
            ctx.fill(row)
            for (i, start) in starts.enumerated() {
                let end = i + 1 < starts.count ? starts[i + 1] : max(phrasesEnd, start)
                guard end >= viewport.timeStart, start <= viewport.timeEnd else { continue }
                let x0 = viewport.x(forTime: start, in: row), x1 = viewport.x(forTime: end, in: row)
                if i > 0 {
                    ctx.setStrokeColor(phraseDivisionColor)
                    ctx.setLineWidth(2)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: x0, y: row.minY))
                    ctx.addLine(to: CGPoint(x: x0, y: row.maxY))
                    ctx.strokePath()
                }
                let fontSize = min(14, row.height * 0.6)
                renderer.drawText("Phrase \(i + 1)", in: ctx,
                                  at: CGPoint(x: (x0 + x1) / 2, y: row.midY + fontSize * 0.35),
                                  size: fontSize, color: .idtapHex("#333333"), anchor: .centerBaseline)
            }
        }
        let tickRect = phraseStarts?.isEmpty == false
            ? CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 2) : r
        if let meter = meterTicks {
            for m in idtapMeterRulerLayout(meter, viewport: viewport, rect: tickRect,
                                           textWidth: { renderer.textWidth($0, size: self.style.axisFontSize) }) {
                ctx.setStrokeColor(style.axisColor)
                ctx.setLineWidth(m.tick.level == 0 ? 1.5 : 1)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: m.x, y: tickRect.minY))
                ctx.addLine(to: CGPoint(x: m.x, y: tickRect.minY + [9, 6, 3][min(m.tick.level, 2)]))
                ctx.strokePath()
                if m.labelled {
                    renderer.drawText(m.tick.label, in: ctx, at: CGPoint(x: m.x + 3, y: tickRect.minY + 6 + style.axisFontSize),
                                      size: style.axisFontSize, color: style.axisColor, anchor: .leftBaseline)
                }
            }
        }
        // XAxis.vue: at least 40 px between ticks.
        for tick in meterTicks != nil ? [] : idtapTimeAxisTicks(viewport: viewport, timeOffset: timeOffset,
                                       target: max(1, Int(r.width / 40))) {
            let r = tickRect
            let x = (viewport.x(forTime: tick.time, in: r)).rounded() + 0.5
            ctx.setStrokeColor(style.axisColor)
            ctx.setLineWidth(1)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: r.minY))
            ctx.addLine(to: CGPoint(x: x, y: r.minY + 5))
            ctx.strokePath()
            // A label that would run past either end of the axis is left off, not clipped.
            let half = renderer.textWidth(tick.label, size: style.axisFontSize) / 2
            guard x - half >= r.minX, x + half <= r.maxX else { continue }
            renderer.drawText(tick.label, in: ctx,
                              at: CGPoint(x: x, y: r.minY + 6 + style.axisFontSize),
                              size: style.axisFontSize, color: style.axisColor, anchor: .centerBaseline)
        }
        for label in labels where viewport.containsTime(label.time) {
            guard let text = label.text, !text.isEmpty else { continue }
            renderer.drawText(text, in: ctx,
                              at: CGPoint(x: viewport.x(forTime: label.time, in: r) + 3, y: r.maxY - 3),
                              size: style.axisFontSize, color: style.labelColor, anchor: .leftBaseline)
        }
        ctx.restoreGState()
    }

    /// Minor ticks per labelled step, so they fall on round values (1 s → quarters, 15 s → 5 s).
    static func minorDivisions(step: Double) -> Int {
        switch step {
        case 0.1: return 2
        case 1, 2, 60, 120, 3600: return 4
        case 15, 30, 900, 1800: return 3
        default: return 5
        }
    }

    static func lifted(_ c: CGColor) -> CGColor {
        guard let rgb = c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let k = rgb.components, k.count >= 3 else { return CGColor(gray: 0.6, alpha: 1) }
        return CGColor(red: (k[0] + 1) / 2, green: (k[1] + 1) / 2, blue: (k[2] + 1) / 2, alpha: 1)
    }

    private func drawMacRuler(in ctx: CGContext, rect r: CGRect, renderer: TimelineRenderer) {
        // Greys are written for the dark ruler; light mode maps each to its counterpart.
        let light = rulerLight
        func gy(_ dark: CGFloat) -> CGColor {
            guard light else { return CGColor(gray: dark, alpha: 1) }
            // Backgrounds (dark ≤ 0.2) become light, lines and text (lighter) become dark.
            let mapped: CGFloat = dark <= 0.2 ? 0.95 - (dark - 0.08) * 0.8 : max(0.08, 1.02 - dark)
            return CGColor(gray: mapped, alpha: 1)
        }
        func line(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat, _ gray: CGFloat, width: CGFloat = 1) {
            ctx.setStrokeColor(gy(gray))
            ctx.setLineWidth(width)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: y0))
            ctx.addLine(to: CGPoint(x: x, y: y1))
            ctx.strokePath()
        }
        ctx.setFillColor(gy(0.15))
        ctx.fill(r)
        let hasPhrases = phraseStarts?.isEmpty == false
        let ticks = hasPhrases ? CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 2) : r

        // The cycle bar: the loop region across the top of the tick row.
        let shown = (pendingRegion ?? region).map { min($0.0, $0.1)...max($0.0, $0.1) }
        let cycleOn = regionActive && pendingRegion == nil
        var yellowBar: CGRect?
        if let range = shown, viewport.intersectsTimeRange(range.lowerBound, range.upperBound) {
            let x0 = max(viewport.x(forTime: range.lowerBound, in: ticks), r.minX - 3)
            let x1 = min(viewport.x(forTime: range.upperBound, in: ticks), r.maxX + 3)
            let bar = CGRect(x: x0, y: ticks.minY + 1, width: max(x1 - x0, 1), height: ticks.height * 0.6)
            if cycleOn { yellowBar = bar }
            ctx.setFillColor(cycleOn ? CGColor(red: 0.93, green: 0.75, blue: 0.20, alpha: 1) : gy(0.36))
            ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
            if onRegionChange != nil {
                // Grips: the bar's ends are what you drag.
                for x in [x0 + 3, x1 - 3] where x > r.minX && x < r.maxX {
                    line(x.rounded(), bar.minY + 2, bar.maxY - 2, cycleOn ? 0.3 : 0.62, width: 2)
                }
            }
        }
        if let ghost = edgeGhost, viewport.containsTime(ghost) {
            let x = viewport.x(forTime: ghost, in: r).rounded() + 0.5
            ctx.saveGState()
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            line(x, r.minY, r.maxY, 0.85)
            ctx.restoreGState()
        }

        // Ticks: tall and labelled on each step, short in between.
        let target = max(1, Int(r.width / 64))
        let step = idtapTimeTickStep(span: viewport.timeSpan, target: target)
        let divisions = Self.minorDivisions(step: step)
        let minor = step / Double(divisions)
        let fontSize: CGFloat = 10
        if let meter = meterTicks {
            // Meter mode: cycles (tall, bright), beats (half), subdivisions (short), bar.beat labels.
            for m in idtapMeterRulerLayout(meter, viewport: viewport, rect: ticks, textWidth: { renderer.textWidth($0, size: fontSize) }) {
                let top = [ticks.minY, ticks.maxY - ticks.height * 0.5, ticks.maxY - 4][min(m.tick.level, 2)]
                line(m.x, top, ticks.maxY, m.tick.level == 0 ? 0.7 : 0.42)
                if m.labelled {
                    renderer.drawText(m.tick.label, in: ctx, at: CGPoint(x: m.x + 3, y: ticks.minY + 1 + fontSize), size: fontSize,
                                      color: gy(m.tick.level == 0 ? 0.92 : 0.72), anchor: .leftBaseline)
                }
            }
        }
        if meterTicks == nil, viewport.timeSpan > 0, CGFloat(minor / viewport.timeSpan) * r.width >= 4 {
            var i = Int((viewport.timeStart / minor).rounded(.down))
            while Double(i) * minor <= viewport.timeEnd {
                if i % divisions != 0 {
                    let x = viewport.x(forTime: Double(i) * minor, in: ticks).rounded() + 0.5
                    let half = divisions % 2 == 0 && i % divisions == divisions / 2
                    line(x, ticks.maxY - (half ? 7 : 4), ticks.maxY, 0.40)
                }
                i += 1
            }
        }
        for tick in meterTicks != nil ? [] : idtapTimeAxisTicks(viewport: viewport, timeOffset: timeOffset, target: target) {
            let x = viewport.x(forTime: tick.time, in: ticks).rounded() + 0.5
            line(x, ticks.minY, ticks.maxY, 0.42)
            let w = renderer.textWidth(tick.label, size: fontSize)
            guard x + 3 + w <= r.maxX else { continue }
            let at = CGPoint(x: x + 3, y: ticks.minY + 1 + fontSize)
            renderer.drawText(tick.label, in: ctx, at: at, size: fontSize, color: gy(0.82), anchor: .leftBaseline)
            // Over the yellow cycle bar the label is dark, cut at the bar's edge, so a label
            // half on the bar reads on both sides.
            if let bar = yellowBar, bar.intersects(CGRect(x: at.x, y: ticks.minY, width: w, height: ticks.height)) {
                ctx.saveGState()
                ctx.clip(to: bar)
                renderer.drawText(tick.label, in: ctx, at: at, size: fontSize, color: CGColor(gray: 0.1, alpha: 1), anchor: .leftBaseline)
                ctx.restoreGState()
            }
        }
        ctx.setFillColor(gy(0.30))
        ctx.fill(CGRect(x: r.minX, y: ticks.maxY - 1, width: r.width, height: 1))

        // The phrase row: each phrase named, divided in the track's colour.
        if let starts = phraseStarts, !starts.isEmpty {
            let row = CGRect(x: r.minX, y: ticks.maxY, width: r.width, height: r.maxY - ticks.maxY)
            ctx.setFillColor(gy(0.19))
            ctx.fill(row)
            for (i, start) in starts.enumerated() {
                let end = i + 1 < starts.count ? starts[i + 1] : max(phrasesEnd, start)
                guard end >= viewport.timeStart, start <= viewport.timeEnd else { continue }
                let x0 = viewport.x(forTime: start, in: row), x1 = viewport.x(forTime: end, in: row)
                if i > 0 {
                    // The track's colour, lifted halfway to white so it reads on the dark row.
                    ctx.setStrokeColor(light ? phraseDivisionColor : Self.lifted(phraseDivisionColor))
                    ctx.setLineWidth(2)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: x0, y: row.minY))
                    ctx.addLine(to: CGPoint(x: x0, y: row.maxY))
                    ctx.strokePath()
                }
                let text = "Phrase \(i + 1)"
                let size = min(11, row.height * 0.55)
                // Centred in the visible part of the phrase; left off when it does not fit.
                let v0 = max(x0, r.minX), v1 = min(x1, r.maxX)
                guard renderer.textWidth(text, size: size) + 8 <= v1 - v0 else { continue }
                renderer.drawText(text, in: ctx, at: CGPoint(x: (v0 + v1) / 2, y: row.midY + size * 0.35),
                                  size: size, color: gy(0.78), anchor: .centerBaseline)
            }
        }
        for label in labels where viewport.containsTime(label.time) {
            guard let text = label.text, !text.isEmpty else { continue }
            renderer.drawText(text, in: ctx,
                              at: CGPoint(x: viewport.x(forTime: label.time, in: r) + 3, y: r.maxY - 3),
                              size: fontSize, color: gy(0.88), anchor: .leftBaseline)
        }

        // The playhead: a line through the ruler and a head on the tick row's floor.
        if let t = playheadTime, viewport.containsTime(t) {
            let x = viewport.x(forTime: t, in: r).rounded() + 0.5
            let color = style.playheadColor
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: ticks.minY))
            ctx.addLine(to: CGPoint(x: x, y: r.maxY))
            ctx.strokePath()
            let y = ticks.maxY, h: CGFloat = 9, w: CGFloat = 5
            ctx.setFillColor(color)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x - w, y: y - h))
            ctx.addLine(to: CGPoint(x: x + w, y: y - h))
            ctx.addLine(to: CGPoint(x: x + w, y: y - 4))
            ctx.addLine(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x - w, y: y - 4))
            ctx.closePath()
            ctx.fillPath()
        }
        ctx.setFillColor(light ? CGColor(gray: 0.62, alpha: 1) : CGColor(gray: 0.08, alpha: 1))
        ctx.fill(CGRect(x: r.minX, y: r.maxY - 1, width: r.width, height: 1))
    }
}

public final class PitchAxisView: TimelinePlatformView {

    public var viewport = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: 6, logFreqMax: 11) {
        didSet { if viewport != oldValue { redraw() } }
    }
    public var style = CanvasStyle() { didSet { redraw() } }
    /// Sargam lines from the piece; when empty the axis falls back to octave ticks in Hz.
    public var sargamLines: [SargamLine] = [] { didSet { redraw() } }
    /// Western names: the axis is a piano keyboard (a MIDI piano roll's), with these twelve
    /// names from C. Nil for the sargam axis.
    public var pianoKeyNames: [String]? { didSet { if pianoKeyNames != oldValue { redraw() } } }

    #if canImport(AppKit)
    public override var isFlipped: Bool { true }
    #endif

    public override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        #if canImport(AppKit)
        wantsLayer = true
        layer?.actions = noImplicitActions
        // Since macOS 14 a view draws past its edges unless told not to; the keyboard's top
        // black key spilled over the zoom corner and the editor bar.
        clipsToBounds = true
        #endif
    }

    public required init?(coder: NSCoder) { super.init(coder: coder) }

    /// Log₂ frequency of MIDI note `m` (A4 = 69 = 440 Hz); `m` may be fractional (key edges).
    static func logFreq(midi m: Double) -> Double { log2(440) + (m - 69) / 12 }
    static let blackKeys: Set<Int> = [1, 3, 6, 8, 10]

    /// The keyboard: white keys across the whole width, black keys over the left 60 % of them,
    /// a line where two white keys meet, and the names on the white keys (each C always, the
    /// rest when the keys are tall enough to read).
    func drawPiano(in ctx: CGContext, rect r: CGRect, names: [String], renderer: TimelineRenderer) {
        let lo = Int(floor(69 + 12 * (viewport.logFreqMin - log2(440)))) - 1
        let hi = Int(ceil(69 + 12 * (viewport.logFreqMax - log2(440)))) + 1
        let y = { (m: Double) in self.viewport.y(forLogFreq: Self.logFreq(midi: m), in: r) }
        let keyH = abs(y(60) - y(61))
        let white = CGColor(gray: 0.97, alpha: 1), black = CGColor(gray: 0.13, alpha: 1)
        let line = CGColor(gray: 0.62, alpha: 1)
        ctx.setFillColor(white)
        ctx.fill(r)
        let blackW = (r.width - 1) * 0.6
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.clip(to: r)
        ctx.setLineWidth(1)
        for m in lo...hi {
            let pc = ((m % 12) + 12) % 12
            let top = y(Double(m) + 0.5), bottom = y(Double(m) - 0.5)
            if Self.blackKeys.contains(pc) {
                ctx.setFillColor(black)
                ctx.fill(CGRect(x: r.minX, y: top, width: blackW, height: bottom - top))
                // The two white keys beside it meet behind its middle.
                let mid = ((top + bottom) / 2).rounded() + 0.5
                ctx.setStrokeColor(line)
                ctx.beginPath(); ctx.move(to: CGPoint(x: r.minX + blackW, y: mid)); ctx.addLine(to: CGPoint(x: r.maxX, y: mid)); ctx.strokePath()
            } else if pc == 4 || pc == 11 {
                // E–F and B–C touch with no black key between.
                let edge = top.rounded() + 0.5
                ctx.setStrokeColor(pc == 11 ? CGColor(gray: 0.35, alpha: 1) : line)
                ctx.beginPath(); ctx.move(to: CGPoint(x: r.minX, y: edge)); ctx.addLine(to: CGPoint(x: r.maxX, y: edge)); ctx.strokePath()
            }
        }
        // Names, at each white key's middle (centred on its own semitone).
        let size = min(style.axisFontSize, max(7, keyH * 1.4))
        for m in lo...hi {
            let pc = ((m % 12) + 12) % 12
            guard !Self.blackKeys.contains(pc), names.indices.contains(pc) else { continue }
            guard pc == 0 || keyH >= 9 else { continue }
            let label = names[pc] + (pc == 0 ? "\(m / 12 - 1)" : "")
            let cy = y(Double(m))
            guard cy > r.minY - 4, cy < r.maxY + 4 else { continue }
            renderer.drawText(label, in: ctx, at: CGPoint(x: r.maxX - 4, y: cy + size / 3),
                              size: size, color: CGColor(gray: pc == 0 ? 0.05 : 0.38, alpha: 1), anchor: .rightBaseline)
        }
        ctx.setStrokeColor(style.axisColor)
        ctx.beginPath(); ctx.move(to: CGPoint(x: r.maxX - 0.5, y: r.minY)); ctx.addLine(to: CGPoint(x: r.maxX - 0.5, y: r.maxY)); ctx.strokePath()
    }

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
        let t0 = CFAbsoluteTimeGetCurrent()
        drawAxis(in: ctx, flipped: true)
        CanvasPerf.axes.add(since: t0)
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
        if let names = pianoKeyNames, names.count == 12 {
            drawPiano(in: ctx, rect: r, names: names, renderer: renderer)
            ctx.restoreGState()
            return
        }
        ctx.setFillColor(style.pitchAxisBackground ?? style.background)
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
        // Labels never overlap: strongest first (sa, then pa, …), and a label closer than one
        // label height to one already kept is dropped. (Fixed rows let two labels either side
        // of a row boundary both through, which printed S over N and P over M.)
        let minGap = style.axisFontSize + 1
        var kept: [(Double, String, Int)] = []
        var keptY: [CGFloat] = []
        for entry in entries.sorted(by: { $0.2 != $1.2 ? $0.2 < $1.2 : $0.0 > $1.0 }) {
            let y = viewport.y(forLogFreq: entry.0, in: r)
            if keptY.contains(where: { abs($0 - y) < minGap }) { continue }
            kept.append(entry)
            keptY.append(y)
        }
        for (lf, label, _) in kept.sorted(by: { $0.0 > $1.0 }) {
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
