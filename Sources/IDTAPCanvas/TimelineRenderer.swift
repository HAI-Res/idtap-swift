// TimelineRenderer — everything that reaches a CGContext.
//
// Pure drawing: give it a context, a rect, a viewport and a cache and it paints one frame. It
// holds no state, starts no animation and knows nothing about views, so the same code serves
// the NSView/UIView, the offscreen snapshot test and the performance test.
//
// Coordinates: (seconds, log2 Hz) through `Viewport`, top-left origin, y downward. In a
// bottom-left-origin context (a plain CGBitmapContext) set `flipped = false` and the renderer
// installs the flip itself.

import CoreGraphics
import CoreText
import Foundation

public struct TimelineRenderer {

    public var style: CanvasStyle
    public var options: DisplayOptions
    /// True when the context already has a top-left origin (NSView with `isFlipped`, UIView,
    /// a bitmap context the caller flipped). False for a raw CGBitmapContext.
    public var flipped: Bool
    /// Points below which consecutive trajectory samples are dropped when building the screen
    /// path. At 0.75 pt the polyline is visually identical and a zoomed-out frame costs a
    /// fraction of the samples.
    public var minPointSpacing: CGFloat = 0.75
    /// Set false to draw every sample (the tests that compare geometry do).
    public var decimates = true

    public init(style: CanvasStyle = CanvasStyle(), options: DisplayOptions = DisplayOptions(),
                flipped: Bool = true) {
        self.style = style
        self.options = options
        self.flipped = flipped
    }

    // MARK: - Frame

    /// Draws the transcription layers (everything above the spectrogram, below the playhead).
    public func draw(in ctx: CGContext,
                     rect: CGRect,
                     viewport: Viewport,
                     cache: DisplayCache?,
                     melograph: MelographData? = nil,
                     selection: Set<String> = []) {
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: rect.maxY + rect.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)   // upright text in a top-left-origin space
        ctx.clip(to: rect)
        if options.sargamLines, let cache {
            drawSargamLines(in: ctx, rect: rect, viewport: viewport, cache: cache)
        }
        if options.melograph, let melograph {
            drawMelograph(in: ctx, rect: rect, viewport: viewport, melograph: melograph)
        }
        if let cache {
            if options.trajectories {
                drawTrajectories(in: ctx, rect: rect, viewport: viewport, cache: cache, selection: selection)
            }
            if options.markers {
                drawMarkers(in: ctx, rect: rect, viewport: viewport, cache: cache)
            }
        }
        ctx.restoreGState()
    }

    public func fillBackground(in ctx: CGContext, rect: CGRect) {
        ctx.setFillColor(style.background)
        ctx.fill(rect)
    }

    // MARK: - Sargam lines

    public func drawSargamLines(in ctx: CGContext, rect: CGRect, viewport: Viewport, cache: DisplayCache) {
        let lines = cache.sargamLines(from: viewport.logFreqMin, to: viewport.logFreqMax)
        guard !lines.isEmpty else { return }
        ctx.setStrokeColor(style.sargamLineColor)
        for line in lines {
            // refreshSargamLines: sa and pa are 2 px, the rest 1 px.
            ctx.setLineWidth(line.rank <= 1 ? style.emphasisedSargamLineWidth : style.sargamLineWidth)
            let y = (viewport.y(forLogFreq: line.logFreq, in: rect)).rounded() + 0.5
            ctx.beginPath()
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            ctx.strokePath()
        }
        if options.inlineSargamLineLabels {
            for line in lines where !line.label.isEmpty {
                let y = viewport.y(forLogFreq: line.logFreq, in: rect)
                drawText(line.label, in: ctx, at: CGPoint(x: rect.minX + 3, y: y - 2),
                         size: style.labelFontSize, color: style.labelColor, anchor: .leftBaseline)
            }
        }
    }

    // MARK: - Melograph

    public func drawMelograph(in ctx: CGContext, rect: CGRect, viewport: Viewport, melograph: MelographData) {
        ctx.setStrokeColor(style.melographColor)
        ctx.setLineWidth(style.melographWidth)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        let path = CGMutablePath()
        var buffer: [CGPoint] = []
        buffer.reserveCapacity(512)
        for chunk in melograph.chunks {
            guard chunk.count >= 2, let first = chunk.first, let last = chunk.last,
                  viewport.intersectsTimeRange(first.t, last.t) else { continue }
            // Chunks arrive in log2 Hz; a value that still looks like a frequency (MelographLayer
            // stores raw Hz) is converted defensively so either form draws.
            let converted = chunk.map { $0.lf > 20 ? SIMDPoint(t: $0.t, lf: log2($0.lf)) : $0 }
            screenPoints(converted, into: &buffer, rect: rect, viewport: viewport)
            if buffer.count >= 2 { path.addLines(between: buffer) }
        }
        if !path.isEmpty {
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    // MARK: - Trajectories

    public func drawTrajectories(in ctx: CGContext, rect: CGRect, viewport: Viewport,
                                 cache: DisplayCache, selection: Set<String>) {
        let indices = cache.entryIndices(from: viewport.timeStart, to: viewport.timeEnd)
        guard !indices.isEmpty else { return }
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        // Grouped by stroke so the context's colour and width change ~8 times a frame instead of
        // once per trajectory — but each trajectory is still stroked on its own. CoreGraphics
        // stroking is superlinear in path size: merging 500 curves into one path costs 5 s where
        // 500 separate strokes cost 11 ms (measured, see HANDOFF.md).
        struct StrokeKey: Hashable { let track: Int; let string: Int; let selected: Bool; let silent: Bool }
        var groups: [StrokeKey: [Int]] = [:]
        for i in indices {
            let traj = cache.entries[i].trajectory
            if options.hiddenTracks.contains(traj.track) { continue }
            let key = StrokeKey(track: traj.track, string: traj.string,
                                selected: selection.contains(traj.id), silent: traj.isSilent)
            groups[key, default: []].append(i)
        }
        var buffer: [CGPoint] = []
        buffer.reserveCapacity(512)
        for (key, idxs) in groups.sorted(by: { ($0.key.track, $0.key.string) < ($1.key.track, $1.key.string) }) {
            var color = style.color(track: key.track, string: key.string, selected: key.selected)
            if key.silent { color = color.idtapWithAlpha(style.silentTrajectoryAlpha) }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(style.width(string: key.string))
            for i in idxs {
                screenPoints(cache.entries[i].trajectory.points, into: &buffer,
                             rect: rect, viewport: viewport)
                guard buffer.count >= 2 else { continue }
                ctx.addLines(between: buffer)
                ctx.strokePath()
            }
        }
    }

    /// Test hook for the drawing benchmark.
    func testScreenPoints(_ points: [SIMDPoint], into out: inout [CGPoint], rect: CGRect, viewport: Viewport) {
        screenPoints(points, into: &out, rect: rect, viewport: viewport)
    }

    /// Fills `out` with the visible polyline in view coordinates, reduced to a per-column
    /// min/max envelope: within one `minPointSpacing`-wide column only the highest and the
    /// lowest sample survive, in sample order. Zoomed in (one sample per column or fewer) this
    /// keeps every point exactly; zoomed out it turns a 200-sample scribble squeezed into three
    /// points of width into six points that fill the same pixels. This is the audio-waveform
    /// trick, and it is what makes a five-minute window affordable.
    private func screenPoints(_ points: [SIMDPoint], into out: inout [CGPoint],
                              rect: CGRect, viewport: Viewport) {
        out.removeAll(keepingCapacity: true)
        guard points.count >= 2, viewport.timeSpan > 0, viewport.logFreqSpan > 0 else { return }
        let sx = rect.width / CGFloat(viewport.timeSpan)
        let sy = rect.height / CGFloat(viewport.logFreqSpan)
        let x0 = rect.minX - CGFloat(viewport.timeStart) * sx
        let y0 = rect.minY + CGFloat(viewport.logFreqMax) * sy
        func project(_ p: SIMDPoint) -> CGPoint {
            CGPoint(x: x0 + CGFloat(p.t) * sx, y: y0 - CGFloat(p.lf) * sy)
        }
        guard decimates, minPointSpacing > 0 else {
            out.append(contentsOf: points.map(project))
            return
        }
        let columnWidth = minPointSpacing
        var column = Int.min
        var lo = CGPoint.zero, hi = CGPoint.zero      // extremes of the current column
        var loFirst = true                            // did the minimum come first in time?
        func flush() {
            guard column != Int.min else { return }
            if lo == hi { out.append(lo) }
            else if loFirst { out.append(lo); out.append(hi) }
            else { out.append(hi); out.append(lo) }
        }
        for p in points {
            let pt = project(p)
            let c = Int((pt.x / columnWidth).rounded(.down))
            if c != column {
                flush()
                column = c
                lo = pt; hi = pt; loFirst = true
            } else if pt.y < hi.y {                   // y grows downward: "hi" is the smaller y
                hi = pt                               // the topmost sample is the later one…
                loFirst = true                        // …so the bottom one came first
            } else if pt.y > lo.y {
                lo = pt
                loFirst = false
            }
        }
        flush()
    }

    // MARK: - Markers

    public func drawMarkers(in ctx: CGContext, rect: CGRect, viewport: Viewport, cache: DisplayCache) {
        let indices = cache.markerIndices(from: viewport.timeStart, to: viewport.timeEnd)
        for i in indices {
            let m = cache.markers[i]
            switch m.kind {
            case .phraseDivision:
                guard options.phraseDivisions else { continue }
                drawVerticalRule(in: ctx, rect: rect, viewport: viewport, time: m.time,
                                 color: style.phraseDivisionColor, width: 1, dash: [4, 3])
            case .sectionStart:
                guard options.phraseDivisions else { continue }
                drawVerticalRule(in: ctx, rect: rect, viewport: viewport, time: m.time,
                                 color: style.sectionStartColor, width: 2, dash: [])
            case .meterPulse:
                guard options.meter else { continue }
                drawMeterPulse(in: ctx, rect: rect, viewport: viewport, marker: m)
            case .sargamLabel, .vowel, .consonant, .bol:
                let isPhoneme = (m.kind == .vowel || m.kind == .consonant || m.kind == .bol)
                if isPhoneme && !options.phonemes { continue }
                if m.kind == .sargamLabel && !options.sargamLabels { continue }
                guard let text = m.text, !text.isEmpty else { continue }
                let y = m.logFreq.map { viewport.y(forLogFreq: $0, in: rect) } ?? (rect.maxY - 6)
                drawText(text, in: ctx, at: CGPoint(x: viewport.x(forTime: m.time, in: rect), y: y - 6),
                         size: style.labelFontSize, color: style.labelColor, anchor: .centerBaseline)
            default:
                drawGlyphMarker(in: ctx, rect: rect, viewport: viewport, marker: m)
            }
        }
    }

    /// Pluck / dampen / hammer / slide / krintin / chikari, drawn at the trajectory's pitch.
    private func drawGlyphMarker(in ctx: CGContext, rect: CGRect, viewport: Viewport, marker m: DisplayMarker) {
        guard let lf = m.logFreq else { return }
        let p = viewport.point(time: m.time, logFreq: lf, in: rect)
        let s = style.markerSize
        let color = style.color(track: m.layer, string: 0, selected: false)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(1.5)
        switch m.kind {
        case .pluck:
            // The web app's d3.symbolCross at size 40; a filled dot reads the same at this scale.
            ctx.fillEllipse(in: CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s))
        case .dampen:
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x - s, y: p.y - s)); ctx.addLine(to: CGPoint(x: p.x + s, y: p.y + s))
            ctx.move(to: CGPoint(x: p.x - s, y: p.y + s)); ctx.addLine(to: CGPoint(x: p.x + s, y: p.y - s))
            ctx.strokePath()
        case .hammerOn, .hammerOff:
            // A small caret, up for a hammer-on and down for a hammer-off.
            let dir: CGFloat = m.kind == .hammerOn ? -1 : 1
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x - s, y: p.y))
            ctx.addLine(to: CGPoint(x: p.x, y: p.y + dir * s))
            ctx.addLine(to: CGPoint(x: p.x + s, y: p.y))
            ctx.strokePath()
        case .slide:
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x - s, y: p.y + s / 2))
            ctx.addLine(to: CGPoint(x: p.x + s, y: p.y - s / 2))
            ctx.strokePath()
        case .krintin:
            // A short tick above the curve.
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x, y: p.y - s))
            ctx.addLine(to: CGPoint(x: p.x, y: p.y - s * 2))
            ctx.strokePath()
        case .chikari:
            // Two stacked ticks, the drone strum.
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x - s / 2, y: p.y - 2)); ctx.addLine(to: CGPoint(x: p.x + s / 2, y: p.y - 2))
            ctx.move(to: CGPoint(x: p.x - s / 2, y: p.y + 2)); ctx.addLine(to: CGPoint(x: p.x + s / 2, y: p.y + 2))
            ctx.strokePath()
        default:
            break
        }
    }

    private func drawMeterPulse(in ctx: CGContext, rect: CGRect, viewport: Viewport, marker m: DisplayMarker) {
        let x = (viewport.x(forTime: m.time, in: rect)).rounded() + 0.5
        // Layer 0 (the deepest pulse) is tallest; each nested layer is half as tall.
        let height = rect.height * 0.12 / CGFloat(1 << min(m.layer, 4))
        ctx.setStrokeColor(style.meterPulseColor)
        ctx.setLineWidth(m.layer == 0 ? 2 : 1)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.beginPath()
        ctx.move(to: CGPoint(x: x, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: x, y: rect.maxY - height))
        ctx.strokePath()
        if let text = m.text, !text.isEmpty, options.sargamLabels {
            drawText(text, in: ctx, at: CGPoint(x: x, y: rect.maxY - height - 3),
                     size: style.labelFontSize - 1, color: style.meterPulseColor, anchor: .centerBaseline)
        }
    }

    private func drawVerticalRule(in ctx: CGContext, rect: CGRect, viewport: Viewport, time: Double,
                                  color: CGColor, width: CGFloat, dash: [CGFloat]) {
        let x = (viewport.x(forTime: time, in: rect)).rounded() + 0.5
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineDash(phase: 0, lengths: dash)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: x, y: rect.minY))
        ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    // MARK: - Playhead

    /// The block playhead: a one-second-wide rectangle at 50 % opacity sitting at
    /// `floor(time)` — it jumps once per second and never slides (PLAN.md non-negotiable 2).
    public func drawBlockPlayhead(in ctx: CGContext, rect: CGRect, viewport: Viewport, time: Double) {
        let start = time.rounded(.down)
        guard viewport.intersectsTimeRange(start, start + 1) else { return }
        let x0 = viewport.x(forTime: start, in: rect)
        let x1 = viewport.x(forTime: start + 1, in: rect)
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: rect.maxY + rect.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.setFillColor(style.playheadColor.idtapWithAlpha(style.playheadAlpha))
        ctx.fill(CGRect(x: x0, y: rect.minY, width: max(x1 - x0, 1), height: rect.height))
        ctx.restoreGState()
    }

    // MARK: - Text

    public enum TextAnchor { case leftBaseline, centerBaseline, rightBaseline }

    /// CoreText, so Devanagari and IPA get font fallback instead of tofu.
    public func drawText(_ string: String, in ctx: CGContext, at point: CGPoint,
                         size: CGFloat, color: CGColor, anchor: TextAnchor) {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil) ??
                   CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributed = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        var x = point.x
        switch anchor {
        case .leftBaseline: break
        case .centerBaseline: x -= width / 2
        case .rightBaseline: x -= width
        }
        ctx.textPosition = CGPoint(x: x, y: point.y)
        CTLineDraw(line, ctx)
    }

    /// Width of a label, for layout decisions (axes).
    public func textWidth(_ string: String, size: CGFloat) -> CGFloat {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil) ??
                   CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: string,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}
