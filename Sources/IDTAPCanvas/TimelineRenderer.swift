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
    /// Text matrix orientation. In an NSView's own flipped drawing the y-down CTM needs a flipped
    /// text matrix to keep glyphs upright; a CALayer delegate context on macOS does not — it
    /// mirrors glyphs when the matrix is flipped. The view sets this per drawing path.
    public var textMatrixFlipped: Bool = true
    /// Points below which consecutive trajectory samples are dropped when building the screen
    /// path. At 0.75 pt the polyline is visually identical and a zoomed-out frame costs a
    /// fraction of the samples.
    public var minPointSpacing: CGFloat = 0.75
    /// Set false to draw every sample (the tests that compare geometry do).
    public var decimates = true
    /// Zoomed out, curves narrower than `bandMaxWidth` are filled as one band per colour instead
    /// of stroked one by one (#12). False strokes every curve (the comparison test does).
    public var bandsNarrowCurves = true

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
                     selection: Set<String> = [],
                     region: ClosedRange<Double>? = nil,
                     playing: Set<String> = []) {
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: rect.maxY + rect.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.textMatrix = textMatrixFlipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity   // upright text in a top-left-origin space
        ctx.clip(to: rect)
        if options.sargamLines, let cache {
            drawSargamLines(in: ctx, rect: rect, viewport: viewport, cache: cache)
        }
        if options.melograph, let melograph {
            drawMelograph(in: ctx, rect: rect, viewport: viewport, melograph: melograph)
        }
        if let cache {
            if options.trajectories {
                drawTrajectories(in: ctx, rect: rect, viewport: viewport, cache: cache, selection: selection, playing: playing)
            }
            if options.markers {
                drawMarkers(in: ctx, rect: rect, viewport: viewport, cache: cache, selection: selection)
            }
        }
        if let region {
            drawRegion(in: ctx, rect: rect, viewport: viewport, region: region, alreadyFlipped: true)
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
        var buffer: [CGPoint] = []
        var converted: [SIMDPoint] = []
        buffer.reserveCapacity(512)
        for chunk in melograph.chunks {
            guard chunk.count >= 2, let first = chunk.first, let last = chunk.last,
                  viewport.intersectsTimeRange(first.t, last.t) else { continue }
            // Chunks arrive in log2 Hz; a value that still looks like a frequency (MelographLayer
            // stores raw Hz) is converted defensively so either form draws.
            converted.removeAll(keepingCapacity: true)
            for p in chunk { converted.append(p.lf > 20 ? SIMDPoint(t: p.t, lf: log2(p.lf)) : p) }
            screenPoints(converted, into: &buffer, rect: rect, viewport: viewport)
            guard buffer.count >= 2 else { continue }
            // One stroke per chunk, for the same reason trajectories are stroked one at a time:
            // CoreGraphics stroking cost grows superlinearly with the size of a single path.
            ctx.addLines(between: buffer)
            ctx.strokePath()
        }
    }

    // MARK: - Trajectories

    public func drawTrajectories(in ctx: CGContext, rect: CGRect, viewport: Viewport,
                                 cache: DisplayCache, selection: Set<String>, playing: Set<String> = []) {
        let indices = cache.entryIndices(from: viewport.timeStart, to: viewport.timeEnd)
        guard !indices.isEmpty else { return }
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        // Grouped by stroke so the context's colour and width change ~8 times a frame instead of
        // once per trajectory — but each trajectory is still stroked on its own. CoreGraphics
        // stroking is superlinear in path size: merging 500 curves into one path costs 5 s where
        // 500 separate strokes cost 11 ms (measured, see HANDOFF.md).
        struct StrokeKey: Hashable { let track: Int; let string: Int; let selected: Bool; let silent: Bool; var playing = false; var faded = false }
        var groups: [StrokeKey: [Int]] = [:]
        for i in indices {
            let traj = cache.entries[i].trajectory
            if options.hiddenTracks.contains(traj.track) { continue }
            let key = StrokeKey(track: traj.track, string: traj.string,
                                selected: selection.contains(traj.id), silent: traj.isSilent,
                                playing: !traj.isSilent && playing.contains(traj.id),
                                faded: options.isFaded(track: traj.track))
            groups[key, default: []].append(i)
        }
        var buffer: [CGPoint] = []
        buffer.reserveCapacity(512)
        // The trajectories being played (Highlight Trajs) are stroked last, on top, wider and in
        // the playing colour.
        // Selected ones go on top of the rest (and under the playing ones), a little wider.
        // The tracks you're not editing go underneath everything, faded.
        func layer(_ k: StrokeKey) -> Int { k.playing ? 2 : k.selected ? 1 : k.faded ? -1 : 0 }
        for (key, idxs) in groups.sorted(by: { (layer($0.key), $0.key.track, $0.key.string) < (layer($1.key), $1.key.track, $1.key.string) }) {
            var color = key.playing ? style.playingTrajectoryColor : style.color(track: key.track, string: key.string, selected: key.selected)
            if key.silent { color = color.idtapWithAlpha(style.silentTrajectoryAlpha) }
            if key.faded && !key.playing { color = color.idtapWithAlpha(color.alpha * style.inactiveTrackAlpha) }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(style.width(string: key.string) + (key.playing ? 1.5 : key.selected ? style.selectedTrajectoryExtraWidth : 0))
            // A selected line gets a border: first a wider stroke in the track's own (darker)
            // colour, then the pale selection colour inside it.
            let outline = key.selected && !key.playing
            // Level of detail (#12): zoomed out, most curves are narrower than a couple of
            // points and stroking each one on its own is most of the frame. Those go into a
            // per-column band instead (the top and bottom of everything drawn in that pixel
            // column), filled once for the whole group; at that width it covers the same pixels.
            // Selected and playing curves are few and keep their strokes and outlines.
            let banding = decimates && bandsNarrowCurves && !key.selected && !key.playing
            let lineWidth = style.width(string: key.string)
            var band = ColumnBand(rect: rect)
            for i in idxs {
                screenPoints(cache.entries[i].trajectory.points, into: &buffer,
                             rect: rect, viewport: viewport)
                guard buffer.count >= 2 else { continue }
                if banding, let first = buffer.first, let last = buffer.last,
                   last.x - first.x < Self.bandMaxWidth {
                    band.add(buffer)
                    continue
                }
                if outline {
                    ctx.saveGState()
                    ctx.setStrokeColor(style.color(track: key.track, string: key.string, selected: false))
                    ctx.setLineWidth(style.width(string: key.string) + style.selectedTrajectoryExtraWidth + 2.5)
                    ctx.addLines(between: buffer)
                    ctx.strokePath()
                    ctx.restoreGState()
                }
                ctx.addLines(between: buffer)
                ctx.strokePath()
            }
            if !band.isEmpty {
                ctx.setFillColor(color)
                band.fill(in: ctx, lineWidth: lineWidth)
            }
        }
    }

    /// Curves narrower than this on screen (points) are drawn as part of a column band.
    static let bandMaxWidth: CGFloat = 2

    /// The top and bottom of everything drawn in each one-point column of `rect`.
    struct ColumnBand {
        let minX: CGFloat
        private let count: Int
        // Allocated on the first add, so a group with no narrow curves costs nothing.
        private var top: [CGFloat] = [], bottom: [CGFloat] = []
        private(set) var isEmpty = true
        private var lo = Int.max, hi = Int.min   // the columns touched

        init(rect: CGRect) {
            minX = rect.minX
            count = max(Int(rect.width.rounded(.up)) + 1, 1)
        }

        /// Adds a polyline: each segment covers the columns between its ends, over its y range.
        mutating func add(_ pts: [CGPoint]) {
            if top.isEmpty {
                top = [CGFloat](repeating: .infinity, count: count)
                bottom = [CGFloat](repeating: -.infinity, count: count)
            }
            for k in 1..<pts.count {
                let a = pts[k - 1], b = pts[k]
                let c0 = max(Int((min(a.x, b.x) - minX).rounded(.down)), 0)
                let c1 = min(Int((max(a.x, b.x) - minX).rounded(.down)), count - 1)
                guard c0 <= c1 else { continue }
                let yTop = min(a.y, b.y), yBottom = max(a.y, b.y)
                for c in c0...c1 {
                    if yTop < top[c] { top[c] = yTop }
                    if yBottom > bottom[c] { bottom[c] = yBottom }
                }
                if c0 < lo { lo = c0 }
                if c1 > hi { hi = c1 }
                isEmpty = false
            }
        }

        /// One fill: each run of touched columns becomes one polygon (its top edge left to
        /// right, its bottom edge back), padded by half of `lineWidth` like a stroke. One simple
        /// outline per run fills far faster than a rect per column.
        func fill(in ctx: CGContext, lineWidth: CGFloat) {
            guard !isEmpty else { return }
            let pad = lineWidth / 2
            let path = CGMutablePath()
            var c = lo
            while c <= hi {
                guard top[c] <= bottom[c] else { c += 1; continue }
                var end = c
                while end + 1 <= hi, top[end + 1] <= bottom[end + 1] { end += 1 }
                let x = { (k: Int) in self.minX + CGFloat(k) + 0.5 }
                path.move(to: CGPoint(x: x(c) - pad, y: top[c] - pad))
                for k in c...end { path.addLine(to: CGPoint(x: x(k), y: top[k] - pad)) }
                path.addLine(to: CGPoint(x: x(end) + pad, y: top[end] - pad))
                path.addLine(to: CGPoint(x: x(end) + pad, y: bottom[end] + pad))
                for k in stride(from: end, through: c, by: -1) { path.addLine(to: CGPoint(x: x(k), y: bottom[k] + pad)) }
                path.addLine(to: CGPoint(x: x(c) - pad, y: bottom[c] + pad))
                path.closeSubpath()
                c = end + 1
            }
            ctx.addPath(path)
            ctx.fillPath()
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

    // Screen-only layout. The editor and the lyric lane always receive the original text.
    struct CurveLabel {
        let point: CGPoint
        let text: String
        let selected: Bool
        let faded: Bool

        var caption: String {
            guard text.prefix(19).count > 18 else { return text }
            let prefix = text.prefix(10)
            return String(prefix.prefix { !$0.isWhitespace }) + "…"
        }

        static func visible(_ labels: [Self], size: CGFloat, width: (String) -> CGFloat) -> [Self] {
            var boxes = [CGRect]()
            var result = [Self]()
            // Selection gets first choice, then the active track, then the background tracks.
            for priority in 0...2 {
                for label in labels where (label.selected ? 0 : label.faded ? 2 : 1) == priority {
                    let w = width(label.caption) + 6, h = size * 1.4 + 3
                    let box = CGRect(x: label.point.x - w / 2, y: label.point.y - h / 2, width: w, height: h)
                    guard !boxes.contains(where: { $0.intersects(box) }) else { continue }
                    boxes.append(box)
                    result.append(label)
                }
            }
            return result
        }
    }

    public func drawMarkers(in ctx: CGContext, rect: CGRect, viewport: Viewport, cache: DisplayCache,
                            selection: Set<String> = []) {
        let indices = cache.markerIndices(from: viewport.timeStart, to: viewport.timeEnd)
        // Where each text label goes this zoom level (cached; scrolling reuses it).
        let layoutKey = DisplayCache.LabelLayoutKey(
            pointsPerSecond: Double(rect.width) / max(viewport.timeSpan, 1e-9),
            pointsPerOctave: Double(rect.height) / max(viewport.logFreqSpan, 1e-9),
            sargam: options.sargamLabels, phonemes: options.phonemes,
            sargamSize: style.sargamLabelFontSize, phonemeSize: style.phonemeFontSize)
        let offsets = cache.labelOffsets(for: layoutKey) { text, size in textWidth(text, size: size) }
        var curveLabels = [CurveLabel]()
        var lane: [(x: CGFloat, text: String, selected: Bool)] = []
        defer { ctx.setAlpha(1) }
        // Level of detail (#12): plucks are by far the most numerous glyph, so they are grouped
        // by colour and drawn after the loop, setting the colour once per group instead of
        // saving the state for every one. Each is still its own small path: CoreGraphics strokes
        // one big path of overlapping triangles far slower (64 ms against 10, measured).
        // Pulses landing on the same pixel column as the last one drawn are skipped.
        struct PluckKey: Hashable { let layer: Int; let string: Int; let selected: Bool; let faded: Bool }
        var plucks: [PluckKey: [CGPoint]] = [:]
        var lastPulse: (x: CGFloat, layer: Int)? = nil
        for i in indices {
            let m = cache.markers[i]
            if m.belongsToTrack, options.hiddenTracks.contains(m.layer) { continue }
            // A faded track's glyphs, labels and divisions fade with it.
            ctx.setAlpha(m.belongsToTrack && options.isFaded(track: m.layer) ? style.inactiveTrackAlpha : 1)
            switch m.kind {
            case .phraseDivision, .sectionStart:
                // renderPhraseDiv: a solid full-height line in the track's colour, 2 px, or 4 px
                // where a section starts; the piece's first phrase has none.
                guard options.phraseDivisions, m.time > 0 else { continue }
                let colors = m.isSelected(in: selection) ? style.selectedTrackColors : style.trackColors
                let color = colors[max(m.layer, 0) % colors.count]
                if style.softPhraseDivisions {
                    drawSoftDivision(in: ctx, rect: rect, viewport: viewport, time: m.time, color: color,
                                     section: m.kind == .sectionStart, selected: m.isSelected(in: selection))
                } else {
                    drawVerticalRule(in: ctx, rect: rect, viewport: viewport, time: m.time, color: color,
                                     width: m.kind == .sectionStart ? 4 : 2, dash: [])
                }
                guard m.kind == .sectionStart else { continue }
                if let text = m.text, !text.isEmpty {
                    let x = viewport.x(forTime: m.time, in: rect)
                    let width = textWidth(text, size: style.sectionLabelFontSize)
                    // Sits to the right of its line, or flips to the left at the edge of the view.
                    let flip = x + width + 8 > rect.maxX
                    drawText(text, in: ctx,
                             at: CGPoint(x: flip ? x - 4 : x + 4, y: rect.minY + style.sectionLabelFontSize + 2),
                             size: style.sectionLabelFontSize, color: style.sectionStartColor,
                             anchor: flip ? .rightBaseline : .leftBaseline)
                }
            case .meterPulse:
                guard options.meter else { continue }
                let px = viewport.x(forTime: m.time, in: rect).rounded()
                if let last = lastPulse, last.x == px, last.layer <= m.layer, m.text?.isEmpty ?? true { continue }
                lastPulse = (px, m.layer)
                drawMeterPulse(in: ctx, rect: rect, viewport: viewport, marker: m)
            case .sargamLabel:
                guard options.sargamLabels, let text = m.text, !text.isEmpty, let lf = m.logFreq else { continue }
                // renderSargam's six placements around the note, in SVG offsets (y downward):
                // 0 below, 1 above, 2 above-left, 3 below-left, 4 above-right, 5 below-right.
                let places: [CGPoint] = [CGPoint(x: 0, y: 15), CGPoint(x: 0, y: -15),
                                         CGPoint(x: -5, y: -15), CGPoint(x: -5, y: 15),
                                         CGPoint(x: 5, y: -15), CGPoint(x: 5, y: 15)]
                let offset = offsets[i] ?? places[min(max(m.position ?? 0, 0), places.count - 1)]
                let p = viewport.point(time: m.time, logFreq: lf, in: rect)
                drawText(text, in: ctx, at: CGPoint(x: p.x + offset.x, y: p.y + offset.y),
                         size: style.sargamLabelFontSize, color: style.labelColor, anchor: .centerMiddle)
            case .bol:
                // renderBol: 14 pt, centred, 15 pt above the curve.
                guard options.phonemes, let text = m.text, !text.isEmpty, let lf = m.logFreq else { continue }
                let p = viewport.point(time: m.time, logFreq: lf, in: rect)
                let o = offsets[i] ?? CGPoint(x: 0, y: -15)
                drawText(text, in: ctx, at: CGPoint(x: p.x + o.x, y: p.y + o.y),
                         size: style.sargamLabelFontSize, color: style.labelColor, anchor: .centerMiddle)
            case .vowel, .consonant:
                // renderVowel / renderEndingConsonant: 15 pt, centred, 14 pt above the curve.
                // Devanagari and IPA arrive as plain text; CoreText substitutes the fonts.
                // The web app strokes a selected trajectory's phoneme in the track's selection
                // colour and leaves the fill black; so does this. A consonant also gets its
                // diamond (renderConsonantSymbols), text or no text.
                if m.kind == .consonant, options.glyphMarkers {
                    drawGlyphMarker(in: ctx, rect: rect, viewport: viewport, marker: m, selected: m.isSelected(in: selection))
                }
                guard options.phonemes, let text = m.text, !text.isEmpty, let lf = m.logFreq else { continue }
                let p = viewport.point(time: m.time, logFreq: lf, in: rect)
                let isSelected = m.isSelected(in: selection)
                let stroke = isSelected ? style.color(track: m.layer, string: 0, selected: true)
                                        : style.phonemeStrokeColor
                let strokeWidth = isSelected ? max(style.phonemeStrokeWidth, 1) : style.phonemeStrokeWidth
                let o = offsets[i] ?? CGPoint(x: 0, y: -14)
                drawText(text, in: ctx, at: CGPoint(x: p.x + o.x, y: p.y + o.y),
                         size: style.phonemeFontSize, color: style.labelColor, anchor: .centerMiddle,
                         strokeColor: stroke, strokeWidth: strokeWidth)
            case .syllable:
                // A syllable start: the web app's diamond on the curve (the consonant symbol,
                // d3.symbolDiamond at area 40) in the track's colour, the selection colour when its
                // syllable is selected, and the syllable's text under it when it has any.
                guard options.syllables, let lf = m.logFreq else { continue }
                let p = viewport.point(time: m.time, logFreq: lf, in: rect)
                let isSelected = m.isSelected(in: selection)
                ctx.saveGState()
                ctx.setAlpha(options.isFaded(track: m.layer) ? style.inactiveTrackAlpha : 1)
                ctx.setFillColor(style.color(track: m.layer, string: m.string, selected: isSelected))
                ctx.beginPath()
                Self.addDiamond(to: ctx, at: p, area: isSelected ? 64 : 40)
                ctx.fillPath()
                ctx.restoreGState()
                if options.syllableTextOnCurve, let text = m.text, !text.isEmpty {
                    curveLabels.append(CurveLabel(point: CGPoint(x: p.x, y: p.y + 18), text: text,
                                                  selected: isSelected, faded: options.isFaded(track: m.layer)))
                }
                // The lane along the bottom holds the edited track's syllables only.
                if options.syllableLane, !options.isFaded(track: m.layer) { lane.append((p.x, m.text ?? "", isSelected)) }
            case .pluck:
                guard options.glyphMarkers, let lf = m.logFreq else { continue }
                let key = PluckKey(layer: m.layer, string: m.string, selected: m.isSelected(in: selection),
                                   faded: options.isFaded(track: m.layer))
                plucks[key, default: []].append(viewport.point(time: m.time, logFreq: lf, in: rect))
            default:
                guard options.glyphMarkers else { continue }
                drawGlyphMarker(in: ctx, rect: rect, viewport: viewport, marker: m,
                                selected: m.isSelected(in: selection))
            }
        }
        ctx.setAlpha(1)
        if !plucks.isEmpty {
            ctx.saveGState()
            ctx.setLineWidth(1.5)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            for (key, points) in plucks.sorted(by: { ($0.key.faded ? 0 : 1, $0.key.selected ? 1 : 0, $0.key.layer, $0.key.string) < ($1.key.faded ? 0 : 1, $1.key.selected ? 1 : 0, $1.key.layer, $1.key.string) }) {
                let color = style.color(track: key.layer, string: key.string, selected: key.selected)
                ctx.setStrokeColor(color)
                ctx.setFillColor(color)
                ctx.setAlpha(key.faded ? style.inactiveTrackAlpha : 1)
                for p in points {
                    ctx.beginPath()
                    addPluck(to: ctx, at: p)
                    ctx.drawPath(using: .fillStroke)
                }
            }
            ctx.restoreGState()
        }
        let size = style.phonemeFontSize
        let labels = CurveLabel.visible(curveLabels, size: size) { textWidth($0, size: size) }
        for label in labels {
            ctx.setAlpha(label.faded ? style.inactiveTrackAlpha : 1)
            drawText(label.caption, in: ctx, at: label.point, size: size, color: style.labelColor,
                     anchor: .centerMiddle, strokeColor: style.phonemeStrokeColor, strokeWidth: style.phonemeStrokeWidth)
        }
        ctx.setAlpha(1)
        drawSyllableLane(lane, in: ctx, rect: rect)
    }

    /// d3.symbolDiamond of the given area (in points squared), centred on `p`.
    static func addDiamond(to ctx: CGContext, at p: CGPoint, area: CGFloat) {
        let tan30 = tan(CGFloat.pi / 6)
        let hy = sqrt(area / (2 * tan30)), hx = hy * tan30
        ctx.move(to: CGPoint(x: p.x, y: p.y - hy))
        ctx.addLine(to: CGPoint(x: p.x + hx, y: p.y))
        ctx.addLine(to: CGPoint(x: p.x, y: p.y + hy))
        ctx.addLine(to: CGPoint(x: p.x - hx, y: p.y))
        ctx.closePath()
    }

    /// Height of the syllable line along the bottom of the plot.
    var syllableLaneHeight: CGFloat { style.phonemeFontSize + 12 }

    /// Baseline that centres a line of `size`-point text on `midY` in the top-left-origin space:
    /// the glyph box rises `ascent` above the baseline and drops `descent` below it. (`.leftMiddle`
    /// puts text high; the other labels were placed against that, so only the lane uses this.)
    func laneBaseline(midY: CGFloat, size: CGFloat) -> CGFloat {
        let laid = TextLineCache.shared.line("Xg", size: size)
        return midY + (laid.ascent - laid.descent) / 2
    }

    /// The syllables' text in one line along the bottom: a box per syllable from its start to the next
    /// syllable's start, so the words read left to right without sitting on the curve or on each other.
    /// The bars on the curve mark where each one starts.
    private func drawSyllableLane(_ items: [(x: CGFloat, text: String, selected: Bool)], in ctx: CGContext, rect: CGRect) {
        guard !items.isEmpty else { return }
        let items = items.sorted { $0.x < $1.x }
        let height = syllableLaneHeight
        let band = CGRect(x: rect.minX, y: rect.maxY - height, width: rect.width, height: height)
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.78))
        ctx.fill(band)
        for (k, item) in items.enumerated() {
            let next = k + 1 < items.count ? items[k + 1].x : item.x + 400
            let box = CGRect(x: item.x, y: band.minY, width: max(2, min(next, item.x + 400) - item.x), height: height)
            if item.selected {
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.22))
                ctx.fill(box)
            }
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.7))
            ctx.fill(CGRect(x: item.x - 0.5, y: band.minY, width: 1, height: height))
            guard !item.text.isEmpty, box.width > 8 else { continue }
            // as large as fits the box, down to 9 pt; past that the text is cut at the box's edge
            var size = style.phonemeFontSize
            while size > 9, textWidth(item.text, size: size) > box.width - 7 { size -= 1 }
            ctx.saveGState()
            ctx.clip(to: box.insetBy(dx: 1, dy: 0))
            drawText(item.text, in: ctx, at: CGPoint(x: item.x + 4, y: laneBaseline(midY: band.midY, size: size)),
                     size: size, color: CGColor(gray: 1, alpha: 1), anchor: .leftBaseline)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    /// Pluck / dampen / hammer / krintin / chikari, drawn at the trajectory's pitch, following
    /// TranscriptionLayer.vue's glyphs so the two implementations read the same.
    private func drawGlyphMarker(in ctx: CGContext, rect: CGRect, viewport: Viewport, marker m: DisplayMarker,
                                 selected: Bool = false) {
        guard let lf = m.logFreq else { return }
        let p = viewport.point(time: m.time, logFreq: lf, in: rect)
        let color = style.color(track: m.layer, string: m.string, selected: selected)
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(1.5)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        switch m.kind {
        case .pluck:
            ctx.beginPath()
            addPluck(to: ctx, at: p)
            ctx.drawPath(using: .fillStroke)
        case .dampen:
            // renderDampener: the "[" bracket at the end of the trajectory, 3 pt stroke.
            ctx.setLineWidth(3)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x - 2, y: p.y - 8))
            ctx.addLine(to: CGPoint(x: p.x, y: p.y - 8))
            ctx.addLine(to: CGPoint(x: p.x, y: p.y + 8))
            ctx.addLine(to: CGPoint(x: p.x - 2, y: p.y + 8))
            ctx.strokePath()
        case .hammerOn, .hammerOff, .krintin:
            // renderKrintin: an L from 10 pt to the left into the note, turning up for a
            // hammer-on and down for a hammer-off (krintin markers without a direction take the
            // hammer-off form, as the web app's arrow does), with an arrowhead on the end.
            let up = (m.kind == .hammerOn)
            let dy: CGFloat = up ? -10 : 10
            ctx.setStrokeColor(style.articulationColor)
            ctx.setFillColor(style.articulationColor)
            ctx.setLineWidth(1.5)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x - 10, y: p.y))
            ctx.addLine(to: CGPoint(x: p.x, y: p.y))
            ctx.addLine(to: CGPoint(x: p.x, y: p.y + dy))
            ctx.strokePath()
            let tip = CGPoint(x: p.x, y: p.y + dy)
            ctx.beginPath()
            ctx.move(to: tip)
            ctx.addLine(to: CGPoint(x: tip.x - 3, y: tip.y - dy / 4))
            ctx.addLine(to: CGPoint(x: tip.x + 3, y: tip.y - dy / 4))
            ctx.closePath()
            ctx.fillPath()
        case .slide:
            // renderKrintin's slides: a vertical 20 pt black arrow at the pitch just before the
            // slide, pointing the way the pitch goes (`text` is "up" or "down"), arrowhead on the end.
            let up = (m.text == "up")
            let dy: CGFloat = up ? -10 : 10
            ctx.setStrokeColor(style.articulationColor)
            ctx.setFillColor(style.articulationColor)
            ctx.setLineWidth(1.5)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x, y: p.y - dy))
            ctx.addLine(to: CGPoint(x: p.x, y: p.y + dy))
            ctx.strokePath()
            let tip = CGPoint(x: p.x, y: p.y + dy)
            ctx.beginPath()
            ctx.move(to: tip)
            ctx.addLine(to: CGPoint(x: tip.x - 3, y: tip.y - dy / 4))
            ctx.addLine(to: CGPoint(x: tip.x + 3, y: tip.y - dy / 4))
            ctx.closePath()
            ctx.fillPath()
        case .consonant:
            // renderConsonantSymbols: d3.symbolDiamond at area 40, filled in the track colour.
            ctx.beginPath()
            Self.addDiamond(to: ctx, at: p, area: 40)
            ctx.fillPath()
        case .chikari:
            // renderChikari: d3.symbolX at area 80, 3 pt stroke, round caps. d3 v7's X spans
            // ±sqrt(size − min(size/6, 1.7)) · 0.6189.
            let a = style.chikariSymbolArea
            let r = sqrt(a - min(a / 6, 1.7)) * 0.6189
            ctx.setLineWidth(3)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p.x - r, y: p.y - r)); ctx.addLine(to: CGPoint(x: p.x + r, y: p.y + r))
            ctx.move(to: CGPoint(x: p.x - r, y: p.y + r)); ctx.addLine(to: CGPoint(x: p.x + r, y: p.y - r))
            ctx.strokePath()
        default:
            break
        }
        ctx.restoreGState()
    }

    /// renderPlucks: d3.symbolTriangle at area 40, rotated 90° so it points along the string,
    /// offset by sqrt(40)/2 in x.
    private func addPluck(to path: CGContext, at p: CGPoint) {
        let area = style.pluckSymbolArea
        let side = sqrt(4 * area / sqrt(3))
        let circumradius = side / sqrt(3)
        let cx = p.x + sqrt(area) / 2
        path.move(to: CGPoint(x: cx + circumradius, y: p.y))                 // apex, rotated 90°
        path.addLine(to: CGPoint(x: cx - circumradius / 2, y: p.y - side / 2))
        path.addLine(to: CGPoint(x: cx - circumradius / 2, y: p.y + side / 2))
        path.closePath()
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

    /// A division as a soft band: a shade of the track's colour that fades out to either side
    /// over a few points, with a faint 1 pt line at its centre. Sections are wider and darker;
    /// a selected division is stronger.
    private func drawSoftDivision(in ctx: CGContext, rect: CGRect, viewport: Viewport, time: Double,
                                  color: CGColor, section: Bool, selected: Bool) {
        let x = (viewport.x(forTime: time, in: rect)).rounded() + 0.5
        let half: CGFloat = section ? 9 : 6
        let peak: CGFloat = (section ? 0.20 : 0.12) * (selected ? 2 : 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = color.converted(to: space, intent: .defaultIntent, options: nil)?.components, c.count >= 3,
              let gradient = CGGradient(colorsSpace: space, colors: [
                CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 0),
                CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: peak),
                CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 0),
              ] as CFArray, locations: [0, 0.5, 1]) else { return }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: x - half, y: rect.minY, width: half * 2, height: rect.height))
        ctx.drawLinearGradient(gradient, start: CGPoint(x: x - half, y: rect.minY), end: CGPoint(x: x + half, y: rect.minY), options: [])
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: (section ? 0.55 : 0.35) * (selected ? 1.6 : 1)))
        ctx.setLineWidth(section ? 1.5 : 1)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.beginPath()
        ctx.move(to: CGPoint(x: x, y: rect.minY))
        ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
        ctx.strokePath()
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

    // MARK: - Loop region

    /// The loop / speed region: a translucent wash between the two times with solid edges.
    /// Drawn synchronously with everything else; it has no animation and no handles that follow
    /// the pointer — a drag redraws it where the finger is and stops there.
    public func drawRegion(in ctx: CGContext, rect: CGRect, viewport: Viewport,
                           region: ClosedRange<Double>, alreadyFlipped: Bool = false) {
        guard viewport.intersectsTimeRange(region.lowerBound, region.upperBound) else { return }
        ctx.saveGState()
        if !alreadyFlipped, !flipped {
            ctx.translateBy(x: 0, y: rect.maxY + rect.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        let x0 = viewport.x(forTime: region.lowerBound, in: rect)
        let x1 = viewport.x(forTime: region.upperBound, in: rect)
        let clipped = CGRect(x: max(min(x0, x1), rect.minX), y: rect.minY,
                             width: min(max(x0, x1), rect.maxX) - max(min(x0, x1), rect.minX),
                             height: rect.height)
        ctx.setFillColor(style.regionColor.idtapWithAlpha(style.regionAlpha))
        ctx.fill(clipped)
        ctx.setStrokeColor(style.regionColor)
        ctx.setLineWidth(style.regionEdgeWidth)
        ctx.setLineDash(phase: 0, lengths: [])
        for x in [x0, x1] where x >= rect.minX - 1 && x <= rect.maxX + 1 {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x.rounded() + 0.5, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x.rounded() + 0.5, y: rect.maxY))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// Small grips at the top and bottom of each region edge, so it reads as draggable.
    public func drawRegionGrips(in ctx: CGContext, rect: CGRect, viewport: Viewport,
                                region: ClosedRange<Double>, gripLength: CGFloat = 14) {
        ctx.saveGState()
        ctx.setStrokeColor(style.regionColor)
        ctx.setLineWidth(style.regionEdgeWidth * 2)
        ctx.setLineCap(.round)
        for time in [region.lowerBound, region.upperBound] {
            guard viewport.containsTime(time) else { continue }
            let x = viewport.x(forTime: time, in: rect).rounded() + 0.5
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: rect.minY + 2))
            ctx.addLine(to: CGPoint(x: x, y: rect.minY + 2 + gripLength))
            ctx.move(to: CGPoint(x: x, y: rect.maxY - 2 - gripLength))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY - 2))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// The dashed line a region edge leaves under the pointer while it is being dragged. The
    /// region itself does not move until release — the same ghost-until-release rule the drag
    /// dots follow, for the same reason.
    public func drawRegionEdgeGhost(in ctx: CGContext, rect: CGRect, viewport: Viewport, time: Double) {
        guard viewport.containsTime(time) else { return }
        ctx.saveGState()
        ctx.setStrokeColor(style.previewColor)
        ctx.setLineWidth(style.previewWidth)
        ctx.setLineDash(phase: 0, lengths: style.previewDash)
        let x = viewport.x(forTime: time, in: rect).rounded() + 0.5
        ctx.beginPath()
        ctx.move(to: CGPoint(x: x, y: rect.minY))
        ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// The dashed outline a whole region leaves while it is being dragged by its middle.
    public func drawRegionGhostOutline(in ctx: CGContext, rect: CGRect, viewport: Viewport,
                                       region: ClosedRange<Double>) {
        guard viewport.intersectsTimeRange(region.lowerBound, region.upperBound) else { return }
        ctx.saveGState()
        ctx.setStrokeColor(style.previewColor)
        ctx.setLineWidth(style.previewWidth)
        ctx.setLineDash(phase: 0, lengths: style.previewDash)
        let x0 = viewport.x(forTime: region.lowerBound, in: rect)
        let x1 = viewport.x(forTime: region.upperBound, in: rect)
        ctx.stroke(CGRect(x: min(x0, x1), y: rect.minY + 1,
                          width: abs(x1 - x0), height: rect.height - 2))
        ctx.restoreGState()
    }

    // MARK: - Draw-mode preview

    /// The shape the user is about to commit, as a dashed polyline with a dot at each point.
    /// Static: it is redrawn when the points change and never animates or tracks the pointer
    /// between changes.
    public func drawPendingPolyline(in ctx: CGContext, rect: CGRect, viewport: Viewport,
                                    points: [SIMDPoint], alreadyFlipped: Bool = false) {
        guard !points.isEmpty else { return }
        ctx.saveGState()
        if !alreadyFlipped, !flipped {
            ctx.translateBy(x: 0, y: rect.maxY + rect.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        let screen = points.map { viewport.point(time: $0.t, logFreq: $0.lf, in: rect) }
        ctx.setStrokeColor(style.previewColor)
        ctx.setLineWidth(style.previewWidth)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        if screen.count >= 2 {
            ctx.setLineDash(phase: 0, lengths: style.previewDash)
            ctx.addLines(between: screen)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        ctx.setFillColor(style.previewColor)
        for p in screen {
            ctx.fillEllipse(in: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
        }
        ctx.restoreGState()
    }

    // MARK: - Tooltip

    /// Size of the tooltip plate for `text` — the view uses it to place the plate in a corner.
    public func tooltipSize(_ text: String) -> CGSize {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let width = lines.map { textWidth($0, size: style.tooltipFontSize) }.max() ?? 0
        let lineHeight = style.tooltipFontSize * 1.35
        return CGSize(width: width + style.tooltipPadding * 2,
                      height: lineHeight * CGFloat(lines.count) + style.tooltipPadding * 2)
    }

    /// Draws the tooltip plate filling `rect`. The view puts `rect` in a fixed corner and never
    /// moves it with the pointer: a plate that follows the mouse is exactly the kind of motion
    /// this package avoids.
    public func drawTooltip(_ text: String, in ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: rect.maxY + rect.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.textMatrix = textMatrixFlipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
        let plate = CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.addPath(plate)
        ctx.setFillColor(style.tooltipBackground)
        ctx.fillPath()
        let lineHeight = style.tooltipFontSize * 1.35
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            drawText(String(line), in: ctx,
                     at: CGPoint(x: rect.minX + style.tooltipPadding,
                                 y: rect.minY + style.tooltipPadding + lineHeight * (CGFloat(i) + 0.5)),
                     size: style.tooltipFontSize, color: style.tooltipTextColor, anchor: .leftMiddle)
        }
        ctx.restoreGState()
    }

    // MARK: - Text

    /// `…Middle` anchors centre the glyphs vertically on the point, the way SVG's
    /// `dominant-baseline: middle` does — that is what every label in TranscriptionLayer.vue uses.
    public enum TextAnchor { case leftBaseline, centerBaseline, rightBaseline
                             case leftMiddle, centerMiddle, rightMiddle }

    /// CoreText, so Devanagari and IPA get font fallback instead of tofu.
    public func drawText(_ string: String, in ctx: CGContext, at point: CGPoint,
                         size: CGFloat, color: CGColor, anchor: TextAnchor,
                         strokeColor: CGColor? = nil, strokeWidth: CGFloat = 0) {
        let laid = TextLineCache.shared.line(string, size: size)
        let line = laid.line, width = laid.width, ascent = laid.ascent, descent = laid.descent
        var x = point.x
        switch anchor {
        case .leftBaseline, .leftMiddle: break
        case .centerBaseline, .centerMiddle: x -= width / 2
        case .rightBaseline, .rightMiddle: x -= width
        }
        var y = point.y
        switch anchor {
        // The text matrix is flipped, so the glyph box hangs the other way: subtracting here
        // is what puts the box's centre on the point (verified in MarkerRenderingTests).
        case .leftMiddle, .centerMiddle, .rightMiddle: y -= (ascent - descent) / 2
        default: break
        }
        // The cached line takes its colours from the context.
        ctx.saveGState()
        if let strokeColor, strokeWidth > 0 {
            // The web app strokes phoneme labels in the track colour over black fill; do the
            // same by drawing the outline first and the fill on top.
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(strokeWidth)
            ctx.setTextDrawingMode(.stroke)
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
        }
        ctx.setTextDrawingMode(.fill)
        ctx.setFillColor(color)
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Width of a label, for layout decisions (axes).
    public func textWidth(_ string: String, size: CGFloat) -> CGFloat {
        TextLineCache.shared.line(string, size: size).width
    }
}

/// Typeset labels, kept so that a redraw does not run CoreText's layout (and font fallback for
/// Devanagari and IPA) again for every label: zooming re-places every label of the piece, and
/// before this each step measured each one afresh (issue #9). Lines take their colour from the
/// context, so one line serves every colour. Thread-safe; bounded.
final class TextLineCache: @unchecked Sendable {
    static let shared = TextLineCache()
    struct Laid { let line: CTLine; let width: CGFloat; let ascent: CGFloat; let descent: CGFloat }
    private struct Key: Hashable { let text: String; let size: CGFloat }
    private var lines: [Key: Laid] = [:]
    private var fonts: [CGFloat: CTFont] = [:]
    private let lock = NSLock()

    func line(_ text: String, size: CGFloat) -> Laid {
        let key = Key(text: text, size: size)
        lock.lock(); defer { lock.unlock() }
        if let hit = lines[key] { return hit }
        let font: CTFont
        if let f = fonts[size] { font = f } else {
            font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            fonts[size] = font
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        if lines.count > 20_000 { lines.removeAll(keepingCapacity: true) }
        let laid = Laid(line: line, width: width, ascent: ascent, descent: descent)
        lines[key] = laid
        return laid
    }
}
