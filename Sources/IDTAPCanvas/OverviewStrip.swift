// OverviewStripView — the whole piece at a glance, and a box saying where you are.
//
// The strip is a static thumbnail: it is rendered once per piece (or size) into a CGImage and
// then only the viewport box is redrawn, so moving around the timeline costs a rectangle. The
// box JUMPS to where the viewport is; it never slides, and a drag on it leaves a dashed ghost
// and reports on release, like every other drag in this package.
//
// The strip is not a scroll view, has no gesture inertia, and animates nothing.

import CoreGraphics
import Foundation
import QuartzCore

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// A downsampled colour image of a constant-Q matrix, made on the CPU.
///
/// The strip cannot use the Metal renderer: it needs one small still image, not a viewport, and
/// making it on the CPU keeps the strip free of a device, a drawable and a present. Columns are
/// max-pooled (a peak that survives one column of a 30-minute piece is exactly what you want to
/// see in a thumbnail); at most `samplesPerCell` source values are read per output pixel, so the
/// cost is bounded by the output size rather than by the recording's length.
public enum SpectrogramThumbnail {

    public static func makeImage(data: SpectrogramData,
                                 shading: SpectrogramShading,
                                 width: Int,
                                 height: Int,
                                 logFreqRange: ClosedRange<Double>? = nil,
                                 samplesPerCell: Int = 8) -> CGImage? {
        guard width > 0, height > 0, data.rows > 0, data.cols > 0,
              data.bytes.count >= data.rows * data.cols else { return nil }
        let range = logFreqRange ?? (data.logFreqMin...data.logFreqMax)
        let table = shading.colormap.rgbaTable()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        data.bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for py in 0..<height {
                // Row 0 of the matrix is the highest frequency; the top of the image is the top
                // of `range`.
                let lfHigh = range.upperBound - (range.upperBound - range.lowerBound) * Double(py) / Double(height)
                let lfLow = range.upperBound - (range.upperBound - range.lowerBound) * Double(py + 1) / Double(height)
                let r0 = max(Int(data.row(forLogFreq: lfHigh)), 0)
                let r1 = min(max(Int(data.row(forLogFreq: lfLow).rounded(.up)), r0 + 1), data.rows)
                let rowStride = max((r1 - r0) / samplesPerCell, 1)
                for px in 0..<width {
                    let c0 = data.cols * px / width
                    let c1 = max(data.cols * (px + 1) / width, c0 + 1)
                    let colStride = max((c1 - c0) / samplesPerCell, 1)
                    var peak: UInt8 = 0
                    var r = r0
                    while r < r1 {
                        let rowBase = base + r * data.cols
                        var c = c0
                        while c < min(c1, data.cols) {
                            let v = rowBase[c]
                            if v > peak { peak = v }
                            c += colStride
                        }
                        r += rowStride
                    }
                    let i = shading.intensity(of: Double(peak))
                    let entry = min(max(Int((i * 255).rounded()), 0), 255) * 4
                    let o = (py * width + px) * 4
                    pixels[o] = table[entry]
                    pixels[o + 1] = table[entry + 1]
                    pixels[o + 2] = table[entry + 2]
                    pixels[o + 3] = 255
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

public final class OverviewStripView: TimelinePlatformView {

    // MARK: - Content

    public var displayPiece: DisplayPiece? {
        didSet {
            cache = displayPiece.map { DisplayCache(piece: $0) }
            invalidateThumbnail()
        }
    }
    public private(set) var cache: DisplayCache?
    /// Optional background: the recording's matrix, downsampled once.
    public var spectrogram: SpectrogramData? { didSet { invalidateThumbnail() } }
    public var showsSpectrogram = true { didSet { invalidateThumbnail() } }
    public var colormap: Colormap = .greys { didSet { invalidateThumbnail() } }
    public var intensityPower: Double = 1 { didSet { invalidateThumbnail() } }
    public var style = CanvasStyle() { didSet { invalidateThumbnail() } }
    /// Which tracks are drawn; `glyphMarkers` is forced off (a whole piece of plucks is noise).
    public var options = DisplayOptions() { didSet { invalidateThumbnail() } }
    /// Pitch extent of the thumbnail. Defaults to the piece's own extent, or the matrix's.
    public var logFreqRange: ClosedRange<Double>? { didSet { invalidateThumbnail() } }
    /// Piece length; taken from `displayPiece` when it is set.
    public var duration: Double = 0 { didSet { invalidateThumbnail() } }

    // MARK: - Viewport box

    /// The timeline's viewport. The box jumps to it; nothing interpolates.
    public var viewport = Viewport(timeStart: 0, timeEnd: 60, logFreqMin: log2(75), logFreqMax: log2(2400)) {
        didSet {
            guard viewport != oldValue else { return }
            redraw()
            #if canImport(AppKit)
            window?.invalidateCursorRects(for: self)
            #endif
        }
    }
    /// A click, a tap, or the release of a box drag: centre the timeline here.
    public var onCenterRequest: ((Double) -> Void)?
    /// How close to the box counts as grabbing it rather than clicking elsewhere.
    public var boxGrabInset: CGFloat = 6

    private var thumbnail: CGImage?
    private var thumbnailSize: CGSize = .zero
    private var draggingBox = false
    private var boxGrabOffset: Double = 0
    private var boxGhost: (Double, Double)?

    #if canImport(AppKit)
    public override var isFlipped: Bool { true }
    #endif

    // MARK: - Setup

    public override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        #if canImport(AppKit)
        wantsLayer = true
        layer?.actions = noImplicitActions
        #else
        isOpaque = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleStripPan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleStripTap(_:))))
        #endif
    }

    public func invalidateThumbnail() {
        thumbnail = nil
        redraw()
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
    public override func layout() {
        super.layout()
        if thumbnailSize != bounds.size { invalidateThumbnail() }
        withoutImplicitAnimations { layer?.actions = noImplicitActions }
    }
    #else
    public override func layoutSubviews() {
        super.layoutSubviews()
        if thumbnailSize != bounds.size { invalidateThumbnail() }
    }
    #endif

    // MARK: - Geometry

    /// The strip's own viewport: the whole piece, across the thumbnail's pitch extent.
    public var stripViewport: Viewport {
        let range = effectiveLogFreqRange
        return Viewport(timeStart: 0, timeEnd: max(effectiveDuration, 0.001),
                        logFreqMin: range.lowerBound, logFreqMax: range.upperBound)
    }

    public var effectiveDuration: Double {
        duration > 0 ? duration : (displayPiece?.duration ?? spectrogram?.duration ?? 1)
    }

    public var effectiveLogFreqRange: ClosedRange<Double> {
        if let logFreqRange { return logFreqRange }
        if let piece = displayPiece, !piece.trajectories.isEmpty {
            var lo = Double.infinity, hi = -Double.infinity
            for t in piece.trajectories {
                for p in t.points { lo = min(lo, p.lf); hi = max(hi, p.lf) }
            }
            if lo < hi {
                let pad = (hi - lo) * 0.08 + 0.05
                return (lo - pad)...(hi + pad)
            }
        }
        if let s = spectrogram { return s.logFreqMin...s.logFreqMax }
        return log2(75)...log2(2400)
    }

    /// The rectangle the current viewport occupies in the strip.
    public func boxRect(for viewport: Viewport) -> CGRect {
        let strip = stripViewport
        let x0 = strip.x(forTime: viewport.timeStart, in: bounds)
        let x1 = strip.x(forTime: viewport.timeEnd, in: bounds)
        // The vertical extent is informative when the timeline is zoomed into part of the range.
        let yTop = strip.y(forLogFreq: min(viewport.logFreqMax, strip.logFreqMax), in: bounds)
        let yBottom = strip.y(forLogFreq: max(viewport.logFreqMin, strip.logFreqMin), in: bounds)
        return CGRect(x: min(x0, x1), y: min(yTop, yBottom),
                      width: max(abs(x1 - x0), 2), height: max(abs(yBottom - yTop), 2))
    }

    public func time(atX x: CGFloat) -> Double {
        min(max(stripViewport.time(forX: x, in: bounds), 0), effectiveDuration)
    }

    // MARK: - Drawing

    #if canImport(AppKit)
    public override func draw(_ dirtyRect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawStrip(in: ctx, flipped: true)
    }
    #else
    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        drawStrip(in: ctx, flipped: true)
    }
    #endif

    /// Thumbnail, then the box. `flipped` false for a plain bitmap (the snapshot, the tests).
    public func drawStrip(in ctx: CGContext, flipped: Bool, rect: CGRect? = nil) {
        let r = rect ?? bounds
        guard r.width > 1, r.height > 1 else { return }
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: r.maxY + r.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.setFillColor(style.background)
        ctx.fill(r)
        if let image = thumbnailImage(size: r.size) {
            // Draw upright: the CGImage's first row is the top of the strip.
            ctx.saveGState()
            ctx.translateBy(x: r.minX, y: r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
            ctx.restoreGState()
        }
        drawBox(in: ctx, rect: r)
        ctx.restoreGState()
    }

    private func drawBox(in ctx: CGContext, rect: CGRect) {
        let box = boxRect(for: viewport)
        // Dim what is off screen in the timeline, so the box reads as "you are here".
        ctx.setFillColor(style.background.idtapWithAlpha(0.55))
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: max(box.minX - rect.minX, 0), height: rect.height))
        ctx.fill(CGRect(x: box.maxX, y: rect.minY, width: max(rect.maxX - box.maxX, 0), height: rect.height))
        ctx.setStrokeColor(style.playheadColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(box.insetBy(dx: 0.75, dy: 0.75))
        if let ghost = boxGhost {
            let strip = stripViewport
            let gx0 = strip.x(forTime: ghost.0, in: rect), gx1 = strip.x(forTime: ghost.1, in: rect)
            ctx.setStrokeColor(style.previewColor)
            ctx.setLineWidth(style.previewWidth)
            ctx.setLineDash(phase: 0, lengths: style.previewDash)
            ctx.stroke(CGRect(x: min(gx0, gx1), y: rect.minY + 1,
                              width: max(abs(gx1 - gx0), 2), height: rect.height - 2))
            ctx.setLineDash(phase: 0, lengths: [])
        }
    }

    /// The cached still. Rebuilt when the piece, the style, the options or the size change —
    /// never when the viewport moves.
    public func thumbnailImage(size: CGSize) -> CGImage? {
        if let thumbnail, thumbnailSize == size { return thumbnail }
        guard size.width >= 1, size.height >= 1 else { return nil }
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        ctx.setFillColor(style.background)
        ctx.fill(rect)
        let strip = stripViewport

        if showsSpectrogram, let spectrogram {
            let shading = SpectrogramShading(power: intensityPower,
                                             maxValue: Double(spectrogram.maxValue()),
                                             colormap: colormap)
            if let image = SpectrogramThumbnail.makeImage(data: spectrogram, shading: shading,
                                                          width: w, height: h,
                                                          logFreqRange: strip.logFreqMin...strip.logFreqMax) {
                ctx.draw(image, in: rect)
            }
        }

        if let cache {
            var renderer = TimelineRenderer(style: style, flipped: false)
            renderer.options = options
            renderer.options.spectrogram = false
            renderer.options.melograph = false
            renderer.options.sargamLines = false
            renderer.options.sargamLabels = false
            renderer.options.phonemes = false
            renderer.options.syllables = false
            renderer.options.meter = false
            renderer.options.glyphMarkers = false      // a whole piece of plucks is noise
            renderer.options.phraseDivisions = true
            renderer.style.trajectoryWidth = 1
            renderer.style.secondStringTrajectoryWidth = 1
            renderer.style.sectionStartWidth = 1.5
            renderer.draw(in: ctx, rect: rect, viewport: strip, cache: cache)
        }

        let image = ctx.makeImage()
        thumbnail = image
        thumbnailSize = size
        return image
    }

    // MARK: - Interaction

    /// Whether a press at `point` lands on the viewport box (so it drags rather than jumps).
    public func isOnBox(_ point: CGPoint) -> Bool {
        boxRect(for: viewport).insetBy(dx: -boxGrabInset, dy: -boxGrabInset).contains(point)
    }

    /// Dragging the box: ghost-until-release, then one `onCenterRequest` with the centre it
    /// landed on. The box itself only moves when the app pushes a new viewport back.
    public func beginBoxDrag(at point: CGPoint) {
        draggingBox = true
        boxGrabOffset = time(atX: point.x) - viewport.timeStart
        boxGhost = (viewport.timeStart, viewport.timeEnd)
        redraw()
    }

    public func updateBoxDrag(to point: CGPoint) {
        guard draggingBox else { return }
        boxGhost = ghostRange(at: point)
        redraw()
    }

    public func endBoxDrag(at point: CGPoint, cancelled: Bool = false) {
        guard draggingBox else { return }
        draggingBox = false
        let ghost = ghostRange(at: point)
        boxGhost = nil
        defer { redraw() }
        guard !cancelled else { return }
        onCenterRequest?((ghost.0 + ghost.1) / 2)
    }

    private func ghostRange(at point: CGPoint) -> (Double, Double) {
        let span = viewport.timeSpan
        var start = time(atX: point.x) - boxGrabOffset
        start = min(max(start, 0), max(effectiveDuration - span, 0))
        return (start, start + span)
    }

    /// A press away from the box: centre the timeline there.
    public func requestCenter(at point: CGPoint) {
        onCenterRequest?(time(atX: point.x))
    }

    #if canImport(AppKit)
    /// Navigation, not editing: the first click in an inactive window acts too, instead of
    /// only bringing the window forward.
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// An open hand over the box (drag it), a pointing hand elsewhere (click to jump), so the
    /// strip reads as something you can work.
    public override func resetCursorRects() {
        super.resetCursorRects()
        // Three rects that do not overlap (AppKit leaves overlapping cursor rects undefined).
        let box = boxRect(for: viewport).insetBy(dx: -boxGrabInset, dy: 0)
        let x0 = min(max(box.minX, bounds.minX), bounds.maxX), x1 = min(max(box.maxX, bounds.minX), bounds.maxX)
        if x0 > bounds.minX {
            addCursorRect(CGRect(x: bounds.minX, y: bounds.minY, width: x0 - bounds.minX, height: bounds.height), cursor: .pointingHand)
        }
        if x1 > x0 {
            addCursorRect(CGRect(x: x0, y: bounds.minY, width: x1 - x0, height: bounds.height), cursor: draggingBox ? .closedHand : .openHand)
        }
        if bounds.maxX > x1 {
            addCursorRect(CGRect(x: x1, y: bounds.minY, width: bounds.maxX - x1, height: bounds.height), cursor: .pointingHand)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isOnBox(p) { beginBoxDrag(at: p) } else { requestCenter(at: p) }
    }

    public override func mouseDragged(with event: NSEvent) {
        updateBoxDrag(to: convert(event.locationInWindow, from: nil))
    }

    public override func mouseUp(with event: NSEvent) {
        endBoxDrag(at: convert(event.locationInWindow, from: nil))
    }
    #else
    @objc private func handleStripPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            beginBoxDrag(at: isOnBox(p) ? p : boxCentreAlignedPoint(p))
        case .changed:
            updateBoxDrag(to: p)
        case .ended, .cancelled, .failed:
            endBoxDrag(at: p, cancelled: g.state != .ended)
        default:
            break
        }
    }

    /// A drag that starts off the box grabs it by its centre, so the finger is not asked to
    /// find a small target first.
    private func boxCentreAlignedPoint(_ point: CGPoint) -> CGPoint {
        let strip = stripViewport
        let centre = strip.x(forTime: viewport.timeStart + viewport.timeSpan / 2, in: bounds)
        return CGPoint(x: centre, y: point.y)
    }

    @objc private func handleStripTap(_ g: UITapGestureRecognizer) {
        requestCenter(at: g.location(in: self))
    }
    #endif
}
