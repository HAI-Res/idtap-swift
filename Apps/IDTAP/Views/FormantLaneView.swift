import AppKit
import IDTAPCore
import IDTAPScore

/// The Formants panel's plot: three lanes of formant trajectories over time (log Hz up), edited the way
/// pitch is on the main plot. Click a curve to select it and show its points; drag a point (a joined
/// neighbour moves with it); drag the diamond of a sloped shape to change its slope; double-click a curve
/// to cut it in two; right-click for its shape, cut and delete; arrow keys nudge the selected point (⌥ ×5;
/// ⌥ with no point: the slope); Shift ←/→ the next point; Tab the next trajectory; 1–7 a shape; Delete;
/// Return commits drawn points; Escape. Pinch or ⌘-scroll zooms in time, ⌥ pinch or ⌥-scroll in Hz; scroll
/// pans. The view only reports: FormantsPanel makes the edits.
final class FormantLaneView: NSView {
    struct Window: Equatable { var t0: Double, t1: Double, lo: Double, hi: Double }
    enum Key { case arrow(dx: Int, dy: Int, alt: Bool, shift: Bool), delete, enter, escape, shape(Int), tab(back: Bool) }
    struct MenuItem { var title: String; var checked = false; var enabled = true; var children: [MenuItem]? = nil; var action: () -> Void = {} }
    /// The up axis: Hz (log) within limits, or a 0–1 value (points held as 2^v, so the log axis is linear in v).
    enum Axis: Equatable { case hz(ClosedRange<Double>), unit }

    // What to draw (set by the panel)
    var lanes: [FormantLane] = [] { didSet { needsDisplay = true } }
    var active = 0 { didSet { needsDisplay = true } }
    var scale = 1.0 { didSet { needsDisplay = true } }
    var selected: Int? { didSet { needsDisplay = true } }
    var selectedDot: Int? { didSet { needsDisplay = true } }
    var pending: [(Double, Double)] = [] { didSet { needsDisplay = true } }
    var drawing = false
    var window_ = Window(t0: 0, t1: 10, lo: 150, hi: 4500) { didSet { needsDisplay = true } }
    var playhead = 0.0 { didSet { if oldValue != playhead { needsDisplay = true } } }
    var editable = true
    var colors: [NSColor] = [.systemBlue, .systemOrange, .systemTeal]
    var axis: Axis = .hz(60...8000) { didSet { needsDisplay = true } }
    /// Bursts, closures and voice-onset delays, drawn over the lanes.
    var events: [VocalEvent] = [] { didSet { needsDisplay = true } }

    // What happens (handled by the panel)
    var onSelect: ((Int?) -> Void)?
    var onSelectDot: ((Int?) -> Void)?
    /// (trajectory, handle, time, sung Hz, ended)
    var onDragPoint: ((Int, Int, Double, Double, Bool) -> Void)?
    /// (trajectory, sung Hz, ended)
    var onDragSlope: ((Int, Double, Bool) -> Void)?
    var onDrawClick: ((Double, Double) -> Void)?
    var onRemovePending: ((Int) -> Void)?
    var onCut: ((Int, Double) -> Void)?
    /// (trajectory under the pointer, time, event under the pointer)
    var onMenu: ((Int?, Double, Int?) -> [MenuItem])?
    /// (event, new time, ended)
    var onDragEvent: ((Int, Double, Bool) -> Void)?
    var onKey: ((Key) -> Bool)?
    var onWindow: ((Window) -> Void)?

    private enum Press { case point(Int, Int), slope(Int), event(Int, Double), none }
    private var press: Press?
    private var pressAt: CGPoint = .zero
    private var dragged = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    private let inset = (l: CGFloat(40), r: CGFloat(8), t: CGFloat(6), b: CGFloat(16))
    var plot: CGRect { CGRect(x: inset.l, y: inset.t, width: max(bounds.width - inset.l - inset.r, 1), height: max(bounds.height - inset.t - inset.b, 1)) }
    func x(_ t: Double) -> CGFloat { plot.minX + CGFloat((t - window_.t0) / max(window_.t1 - window_.t0, 1e-6)) * plot.width }
    func t(_ x: CGFloat) -> Double { window_.t0 + Double((x - plot.minX) / plot.width) * (window_.t1 - window_.t0) }
    func y(_ hz: Double) -> CGFloat {
        let f = (log2(max(hz, 1)) - log2(window_.lo)) / (log2(window_.hi) - log2(window_.lo))
        return plot.maxY - CGFloat(f) * plot.height
    }
    func hz(_ y: CGFloat) -> Double { exp2(log2(window_.lo) + Double((plot.maxY - y) / plot.height) * (log2(window_.hi) - log2(window_.lo))) }

    private var lane: FormantLane? { lanes.indices.contains(active) ? lanes[active] : nil }

    /// The event whose start line is within a few points of p.
    func event(at p: CGPoint) -> Int? {
        events.indices.filter { abs(x(events[$0].t) - p.x) <= 4 }.min { abs(x(events[$0].t) - p.x) < abs(x(events[$1].t) - p.x) }
    }

    private var hzLimits: ClosedRange<Double> {
        switch axis { case .hz(let r): return r; case .unit: return exp2(-0.05)...exp2(1.05) }
    }

    /// The selected trajectory's points (sung Hz) and, for a sloped shape, its slope diamond.
    func handles() -> (points: [CGPoint], slope: CGPoint?) {
        guard let l = lane, let i = selected, l.trajectories.indices.contains(i), !l.trajectories[i].isSilent else { return ([], nil) }
        let tr = l.trajectories[i], s = l.starts[i]
        let xs = tr.handleXs
        let pts = xs.enumerated().map { h, xx in CGPoint(x: x(s + xx * tr.durTot), y: y(tr.hz[tr.point(ofHandle: h)] * scale)) }
        var slope: CGPoint?
        if let seg = tr.slopeSegment, xs.indices.contains(seg.points.1), let v = tr.value(at: (xs[seg.points.0] + xs[seg.points.1]) / 2) {
            slope = CGPoint(x: x(s + (xs[seg.points.0] + xs[seg.points.1]) / 2 * tr.durTot), y: y(v * scale))
        }
        return (pts, slope)
    }

    /// The sounding trajectory of the active lane whose curve passes within a few points of p.
    func trajectory(at p: CGPoint) -> Int? {
        guard let l = lane, let (i, s) = l.locate(t(p.x)), !l.trajectories[i].isSilent else { return nil }
        let tr = l.trajectories[i]
        guard let v = tr.value(at: (t(p.x) - s) / tr.durTot) else { return nil }
        return abs(y(v * scale) - p.y) <= 7 ? i : nil
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        let p = plot
        let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.secondaryLabelColor]
        g.setStrokeColor(NSColor.separatorColor.cgColor); g.setLineWidth(1); g.stroke(p)
        // Hz grid (or 0–1), as many lines as fit
        let unit = axis == .unit
        let grid: [Double] = unit ? [0, 0.25, 0.5, 0.75, 1].map { exp2($0) }
            : [100, 150, 200, 300, 400, 500, 700, 1000, 1500, 2000, 3000, 4000, 5000, 6000, 8000, 10000, 12000, 16000]
        var lastY = CGFloat.infinity
        for f in grid where f >= window_.lo && f <= window_.hi {
            let yy = y(f)
            guard lastY - yy > 14 else { continue }
            lastY = yy
            g.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.5).cgColor); g.setLineWidth(0.5)
            g.move(to: CGPoint(x: p.minX, y: yy)); g.addLine(to: CGPoint(x: p.maxX, y: yy)); g.strokePath()
            let s = unit ? String(format: "%g", log2(f))
                : f >= 1000 ? (f / 1000 == (f / 1000).rounded() ? "\(Int(f / 1000))k" : String(format: "%.1fk", f / 1000)) : "\(Int(f))"
            let str = NSAttributedString(string: s, attributes: label)
            str.draw(at: CGPoint(x: p.minX - str.size().width - 4, y: yy - 6))
        }
        g.saveGState(); g.clip(to: p)
        // events under the lanes: closures grey, voice-onset delays teal, bursts a red line
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8.5, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
        for e in events where e.t + e.length >= window_.t0 && e.t <= window_.t1 {
            let x0 = x(e.t)
            switch e.kind {
            case .closure, .vot:
                let c: NSColor = e.kind == .closure ? .systemGray : .systemTeal
                g.setFillColor(c.withAlphaComponent(0.18).cgColor)
                g.fill(CGRect(x: x0, y: p.minY, width: max(x(e.t + e.length) - x0, 1), height: p.height))
                g.setStrokeColor(c.withAlphaComponent(0.7).cgColor)
            case .burst:
                g.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.8).cgColor)
            }
            g.setLineWidth(1.2)
            g.move(to: CGPoint(x: x0, y: p.minY)); g.addLine(to: CGPoint(x: x0, y: p.maxY)); g.strokePath()
            NSAttributedString(string: e.kind == .closure ? "cl" : e.kind == .vot ? "vot" : "b", attributes: small)
                .draw(at: CGPoint(x: x0 + 2, y: p.minY + 1))
        }
        // inactive lanes first, faded; then the active one
        for q in lanes.indices.filter({ $0 != active }) + [active] where lanes.indices.contains(q) {
            let l = lanes[q], on = q == active
            for (i, s) in l.starts.enumerated() {
                let tr = l.trajectories[i]
                guard !tr.isSilent, s + tr.durTot >= window_.t0, s <= window_.t1 else { continue }
                let steps = max(6, Int(x(s + tr.durTot) - x(s)) / 2)
                let path = CGMutablePath()
                for j in 0...steps {
                    let xx = Double(j) / Double(steps)
                    guard let v = tr.value(at: xx) else { continue }
                    let pt = CGPoint(x: x(s + xx * tr.durTot), y: y(v * scale))
                    if j == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                let sel = on && selected == i
                // the voice's own (fitted) are lighter than drawn ones
                let alpha: CGFloat = on ? (tr.fromVoice ? 0.55 : 1) : (tr.fromVoice ? 0.2 : 0.4)
                g.setStrokeColor(colors[q].withAlphaComponent(alpha).cgColor)
                g.setLineWidth(sel ? 3.5 : (on ? (tr.fromVoice ? 1.5 : 2.2) : 1.2))
                g.addPath(path); g.strokePath()
                // where one trajectory meets the next
                // (only with room for them: at least 12 points between joints)
                if on, i > 0, !l.trajectories[i - 1].isSilent, let v = tr.hz.first,
                   x(s) - x(l.starts[i - 1]) >= 12, x(s + tr.durTot) - x(s) >= 12 {
                    let c = CGPoint(x: x(s), y: y(v * scale))
                    g.setFillColor(colors[q].withAlphaComponent(alpha).cgColor)
                    g.fillEllipse(in: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4))
                }
            }
        }
        // the selected trajectory's points
        let (pts, slope) = handles()
        for (h, c) in pts.enumerated() {
            let r: CGFloat = selectedDot == h ? 6 : 4.5
            g.setFillColor(colors[active].cgColor)
            g.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            g.setStrokeColor(NSColor.white.cgColor); g.setLineWidth(selectedDot == h ? 2 : 1)
            g.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        }
        if let c = slope {
            let d = CGMutablePath()
            d.move(to: CGPoint(x: c.x, y: c.y - 5)); d.addLine(to: CGPoint(x: c.x + 5, y: c.y))
            d.addLine(to: CGPoint(x: c.x, y: c.y + 5)); d.addLine(to: CGPoint(x: c.x - 5, y: c.y)); d.closeSubpath()
            g.setFillColor(NSColor.windowBackgroundColor.cgColor); g.addPath(d); g.fillPath()
            g.setStrokeColor(colors[active].cgColor); g.setLineWidth(1.5); g.addPath(d); g.strokePath()
        }
        for (pt, f) in pending {
            let c = CGPoint(x: x(pt), y: y(f))
            g.setStrokeColor(colors[active].cgColor); g.setLineWidth(2)
            g.strokeEllipse(in: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
        }
        let px = x(playhead)
        g.setStrokeColor(NSColor.systemOrange.withAlphaComponent(0.8).cgColor); g.setLineWidth(1)
        g.move(to: CGPoint(x: px, y: p.minY)); g.addLine(to: CGPoint(x: px, y: p.maxY)); g.strokePath()
        g.restoreGState()
        NSAttributedString(string: String(format: "%.2f s", window_.t0), attributes: label).draw(at: CGPoint(x: p.minX + 2, y: p.maxY + 2))
        let end = NSAttributedString(string: String(format: "%.2f s", window_.t1), attributes: label)
        end.draw(at: CGPoint(x: p.maxX - end.size().width - 2, y: p.maxY + 2))
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        press = nil; pressAt = p; dragged = false
        guard editable, plot.contains(p) else { return }
        if drawing {
            if let k = pending.firstIndex(where: { hypot(x($0.0) - p.x, y($0.1) - p.y) < 7 }) { onRemovePending?(k); return }
            onDrawClick?(t(p.x), hz(p.y))
            return
        }
        let (pts, slope) = handles()
        if let c = slope, hypot(c.x - p.x, c.y - p.y) < 8, let i = selected { press = .slope(i); return }
        if let (h, _) = pts.enumerated().map({ ($0.offset, hypot($0.element.x - p.x, $0.element.y - p.y)) }).filter({ $0.1 < 9 }).min(by: { $0.1 < $1.1 }),
           let i = selected {
            press = .point(i, h); return
        }
        let hit = trajectory(at: p)
        if event.clickCount == 2, let i = hit { onCut?(i, t(p.x)); return }
        if hit == nil, let e = self.event(at: p) { press = .event(e, events[e].t - t(p.x)); return }
        press = Press.none
        onSelect?(hit)
        onSelectDot?(nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !dragged, hypot(p.x - pressAt.x, p.y - pressAt.y) < 3 { return }
        dragged = true
        switch press {
        case .point(let i, let h)?: onDragPoint?(i, h, t(p.x), hz(p.y), false)
        case .slope(let i)?: onDragSlope?(i, hz(p.y), false)
        case .event(let e, let off)?: onDragEvent?(e, t(p.x) + off, false)
        default: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { press = nil }
        switch press {
        case .point(let i, let h)?:
            if dragged { onDragPoint?(i, h, t(p.x), hz(p.y), true) } else { onSelectDot?(selectedDot == h ? nil : h) }
        case .slope(let i)?:
            if dragged { onDragSlope?(i, hz(p.y), true) }
        case .event(let e, let off)?:
            if dragged { onDragEvent?(e, t(p.x) + off, true) }
        default: break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let hit = trajectory(at: p)
        if let hit { onSelect?(hit) }
        guard let items = onMenu?(hit, t(p.x), hit == nil ? self.event(at: p) : nil), !items.isEmpty else { return }
        NSMenu.popUpContextMenu(menu(items), with: event, for: self)
    }

    private final class Target: NSObject {
        let action: () -> Void
        init(_ a: @escaping () -> Void) { action = a }
        @objc func fire(_ sender: Any?) { action() }
    }
    private var targets: [Target] = []
    private func menu(_ items: [MenuItem]) -> NSMenu {
        let m = NSMenu(); m.autoenablesItems = false
        for it in items {
            if it.title == "-" { m.addItem(.separator()); continue }
            let t = Target(it.action); targets.append(t)
            let mi = NSMenuItem(title: it.title, action: #selector(Target.fire(_:)), keyEquivalent: "")
            mi.target = t; mi.isEnabled = it.enabled; mi.state = it.checked ? .on : .off
            if let c = it.children { mi.submenu = menu(c); mi.action = nil }
            m.addItem(mi)
        }
        return m
    }

    // MARK: Zoom and pan

    private func changed(_ w: Window) { window_ = w; onWindow?(w) }

    func zoomTime(by f: Double, around tc: Double? = nil) {
        var w = window_
        let c = tc ?? (w.t0 + w.t1) / 2
        let span = min(max((w.t1 - w.t0) / f, 0.2), 3600)
        let k = (c - w.t0) / max(w.t1 - w.t0, 1e-9)
        w.t0 = c - k * span; w.t1 = w.t0 + span
        if w.t0 < 0 { w.t1 -= w.t0; w.t0 = 0 }
        changed(w)
    }

    func zoomHz(by f: Double, around hc: Double? = nil) {
        var w = window_
        let c = log2(hc ?? sqrt(w.lo * w.hi)), a = log2(w.lo), b = log2(w.hi)
        guard axis != .unit else { return }
        let lim = hzLimits
        let span = min(max((b - a) / f, 0.5), log2(lim.upperBound / lim.lowerBound))
        let k = (c - a) / (b - a)
        w.lo = max(lim.lowerBound, exp2(c - k * span)); w.hi = min(lim.upperBound, exp2(log2(w.lo) + span))
        changed(w)
    }

    func pan(dt: Double = 0, dOct: Double = 0) {
        var w = window_
        if dt != 0 { let d = max(dt, -w.t0); w.t0 += d; w.t1 += d }
        if dOct != 0, axis != .unit {
            let lim = hzLimits
            let d = min(max(dOct, log2(lim.lowerBound) - log2(w.lo)), log2(lim.upperBound) - log2(w.hi))
            w.lo = exp2(log2(w.lo) + d); w.hi = exp2(log2(w.hi) + d)
        }
        changed(w)
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let alt = event.modifierFlags.contains(.option), cmd = event.modifierFlags.contains(.command)
        let dy = event.hasPreciseScrollingDeltas ? Double(event.scrollingDeltaY) : Double(event.scrollingDeltaY) * 10
        let dx = event.hasPreciseScrollingDeltas ? Double(event.scrollingDeltaX) : Double(event.scrollingDeltaX) * 10
        if cmd { zoomTime(by: pow(1.01, dy), around: t(p.x)); return }
        if alt { zoomHz(by: pow(1.01, dy), around: hz(p.y)); return }
        let span = window_.t1 - window_.t0, oct = log2(window_.hi) - log2(window_.lo)
        if event.hasPreciseScrollingDeltas {
            pan(dt: -dx / Double(plot.width) * span, dOct: dy / Double(plot.height) * oct)
        } else {
            pan(dt: -dy / Double(plot.width) * span)
        }
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.option) { zoomHz(by: 1 + Double(event.magnification), around: hz(p.y)) }
        else { zoomTime(by: 1 + Double(event.magnification), around: t(p.x)) }
    }

    // MARK: Keys

    /// The editor's menu has plain-key shortcuts (arrows, Delete, Return, Escape, 1–8, Tab) for the main
    /// plot; while this view has the keys, they are this view's (the window asks views before the menu).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        if event.modifierFlags.contains(.command) { return super.performKeyEquivalent(with: event) }
        return handle(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handle(event) { super.keyDown(with: event) }
    }

    func handle(_ event: NSEvent) -> Bool {
        let alt = event.modifierFlags.contains(.option), shift = event.modifierFlags.contains(.shift)
        let key: Key?
        switch event.keyCode {
        case 123: key = .arrow(dx: -1, dy: 0, alt: alt, shift: shift)
        case 124: key = .arrow(dx: 1, dy: 0, alt: alt, shift: shift)
        case 125: key = .arrow(dx: 0, dy: -1, alt: alt, shift: shift)
        case 126: key = .arrow(dx: 0, dy: 1, alt: alt, shift: shift)
        case 51, 117: key = .delete
        case 36, 76: key = .enter
        case 53: key = .escape
        case 48: key = .tab(back: shift)
        default:
            if let c = event.charactersIgnoringModifiers, let n = Int(c), (1...7).contains(n) { key = .shape(n) } else { key = nil }
        }
        guard let key else { return false }
        return onKey?(key) ?? false
    }
}
