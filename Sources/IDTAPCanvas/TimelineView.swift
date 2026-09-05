// TimelineView — the transcription over the spectrogram, on macOS and iPadOS.
//
// PLAN.md non-negotiable 2: nothing on screen translates smoothly. This view owns its viewport,
// is never placed inside a scroll view, scrolls in quantised steps, and draws synchronously.
// Every layer mutation runs inside a CATransaction with actions disabled, and every layer this
// file creates has its implicit actions nulled out, so a stray animation cannot appear even if
// some other code changes a property. Opacity fades (the dotted playhead) are the one motion
// that is allowed, because they do not move anything.
//
// Layers, bottom to top:
//   spectrogramLayer  CAMetalLayer, drawn by SpectrogramRenderer
//   the view itself   melograph + transcription through CoreGraphics in draw(_:)
//   overlayLayer      playhead and selection
//
// The axes are sibling views (TimeAxisView, PitchAxisView) reading the same viewport in the
// same pass — no throttling, no mirroring.

import CoreGraphics
import Foundation
import QuartzCore

#if canImport(AppKit)
import AppKit
public typealias TimelinePlatformView = NSView
#elseif canImport(UIKit)
import UIKit
public typealias TimelinePlatformView = UIView
#endif

/// Runs `body` with CoreAnimation's implicit actions off.
@inline(__always)
public func withoutImplicitAnimations(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

/// The null action table every layer in this package gets.
let noImplicitActions: [String: CAAction] = [
    "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull(),
    "backgroundColor": NSNull(), "frame": NSNull(), "transform": NSNull(),
    "sublayers": NSNull(), "hidden": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(),
]

public final class TimelineView: TimelinePlatformView {

    // MARK: - Content

    public var displayPiece: DisplayPiece? {
        didSet {
            cache = displayPiece.map { DisplayCache(piece: $0) }
            limits.duration = displayPiece?.duration ?? limits.duration
            redraw()
        }
    }
    public private(set) var cache: DisplayCache?

    public var spectrogram: SpectrogramData? {
        didSet {
            spectrogramRenderer?.setData(spectrogram)
            redraw()
        }
    }
    public var melograph: MelographData? { didSet { redraw() } }
    public var selection: Set<String> = [] { didSet { redraw() } }
    /// Control points to draw for the selected trajectory; dragging one and releasing calls
    /// `onHandleDragEnd`. Nothing moves until release except a hollow ghost under the pointer.
    public var dragHandles: [DragHandle] = [] { didSet { redraw() } }
    public var handleRadius: CGFloat = 5
    public var onHandleDragEnd: ((DragHandle, Double, Double) -> Void)?
    /// A press-and-release on a handle without movement.
    public var onHandleClick: ((DragHandle) -> Void)?
    /// Right-click: the app returns the items for what is under the pointer (trajectory, marker,
    /// or nothing) at (time, logFreq). Empty means no menu.
    public var onContextMenu: ((DisplayTrajectory?, DisplayMarker?, Double, Double) -> [ContextMenuItem])?
    /// Index of the handle drawn emphasised (the app's selected dot).
    public var selectedHandleIndex: Int? { didSet { redraw() } }
    private var draggingHandle: DragHandle?
    private var dragStart: CGPoint?
    private var dragGhost: CGPoint?
    /// Rubber-band selection: shift-drag on the background. Reports the ids of trajectories
    /// with any point inside the rectangle.
    public var onSelectionRect: (([String], Bool) -> Void)?
    private var selectionRectStart: CGPoint?
    private var selectionRect: CGRect?
    /// The loop / speed region, in musical time. Set by the app, or by a drag when
    /// `regionMode` is on (or a drag on the TimeAxisView, which reports through its own
    /// `onRegionChange`).
    public var region: (Double, Double)? {
        didSet { if !idtapRegionsEqual(region, oldValue) { redraw() } }
    }
    /// When true a plain drag on the background draws a region instead of doing nothing;
    /// shift-drag still rubber-bands the selection.
    public var regionMode = false
    /// A drag reports the new region on release; a click without a drag reports nil (cleared).
    public var onRegionChange: (((Double, Double)?) -> Void)?
    private var regionDragStart: CGPoint?
    private var pendingRegion: (Double, Double)?
    /// A short, motion-free plate the app fills from `onHover`. It sits in a fixed corner and
    /// never follows the pointer.
    public var tooltipText: String? {
        didSet { if tooltipText != oldValue { redrawContentsPublic() } }
    }
    public enum TooltipCorner: Sendable { case topLeading, topTrailing, bottomLeading, bottomTrailing }
    public var tooltipCorner: TooltipCorner = .topTrailing
    public var tooltipMargin: CGFloat = 8
    #if canImport(UIKit)
    private var editMenuInteraction: UIEditMenuInteraction?
    fileprivate var pendingContextMenuItems: [ContextMenuItem] = []
    #endif

    // MARK: - Viewport

    public var limits = ViewportLimits(duration: 0)
    public var viewport = Viewport(timeStart: 0, timeEnd: 60,
                                   logFreqMin: log2(75), logFreqMax: log2(2400)) {
        didSet { if viewport != oldValue { redraw() } }
    }

    /// The web app's `horizontalMoveGraph` default.
    public var stepScrollFraction: Double = 0.85
    /// Wheel/trackpad: accumulate this many points of scroll before taking one step, and take
    /// a step of this fraction of the visible span. No per-event translation, ever.
    public var wheelStepThreshold: CGFloat = 50
    public var wheelStepFraction: Double = 0.25
    /// Pinch: accumulate this much magnification before one discrete zoom step of this factor.
    public var pinchStepThreshold: CGFloat = 0.12
    public var zoomStepFactor: Double = 0.8

    // MARK: - Playhead

    public var playheadTime: Double = 0 { didSet { updatePlayhead() } }
    public var playheadStyle: PlayheadStyle = .block { didSet { rebuildPlayhead() } }
    /// Seconds between dotted-playhead lines, and how long each takes to fade out.
    public var dotInterval: Double = 0.25
    public var dotFadeDuration: Double = 1.0
    /// When true the viewport steps forward once the playhead leaves it (one jump, no follow).
    public var followsPlayhead = false

    // MARK: - Appearance

    public var style = CanvasStyle() { didSet { rebuildPlayhead(); redraw() } }
    public var options = DisplayOptions() { didSet { redraw() } }
    public var colormap: Colormap = .viridis { didSet { redraw() } }
    /// The spectrogram worker's intensity exponent.
    public var intensityPower: Double = 1 { didSet { redraw() } }

    // MARK: - Callbacks

    public var onTrajectoryClick: ((DisplayTrajectory) -> Void)?
    public var onMarkerClick: ((DisplayMarker) -> Void)?
    /// (time, log2 Hz) of a click that hit nothing.
    public var onBackgroundClick: ((Double, Double) -> Void)?
    /// (time, log2 Hz, trajectory under the pointer) — macOS only.
    public var onHover: ((Double, Double, DisplayTrajectory?) -> Void)?
    /// Fired after any viewport change the view made itself (scroll, zoom, follow).
    public var onViewportChange: ((Viewport) -> Void)?

    // MARK: - Internals

    private let spectrogramLayer = CAMetalLayer()
    private let overlayLayer = CALayer()
    private let blockPlayheadLayer = CALayer()
    private var dotLayers: [CALayer] = []
    private var lastDotTime: Double = -.infinity
    private var lastBlockSecond: Double = .nan
    private var spectrogramRenderer: SpectrogramRenderer?
    private var renderer = TimelineRenderer()
    private var scrollAccumulator: CGFloat = 0
    private var verticalScrollAccumulator: CGFloat = 0
    private var pinchAccumulator: CGFloat = 0

    #if canImport(AppKit)
    private var trackingAreaRef: NSTrackingArea?
    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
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
        layerContentsRedrawPolicy = .duringViewResize
        #endif
        guard let hostLayer = hostingLayer else { return }
        hostLayer.actions = noImplicitActions
        hostLayer.masksToBounds = true

        spectrogramRenderer = SpectrogramRenderer()
        spectrogramLayer.actions = noImplicitActions
        spectrogramLayer.pixelFormat = .bgra8Unorm
        spectrogramLayer.framebufferOnly = false
        spectrogramLayer.isOpaque = false
        spectrogramLayer.device = spectrogramRenderer?.device
        spectrogramLayer.presentsWithTransaction = true
        hostLayer.addSublayer(spectrogramLayer)

        overlayLayer.actions = noImplicitActions
        hostLayer.addSublayer(overlayLayer)

        blockPlayheadLayer.actions = noImplicitActions
        blockPlayheadLayer.backgroundColor = style.playheadColor.idtapWithAlpha(style.playheadAlpha)
        blockPlayheadLayer.isHidden = true
        overlayLayer.addSublayer(blockPlayheadLayer)

        #if canImport(UIKit)
        isOpaque = true
        backgroundColor = nil
        // One finger: scroll in steps, or drag a handle if the finger starts on one.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        // Two fingers dragged in parallel: rubber-band selection (the Mac's shift-drag). A pinch
        // changes the distance between the fingers and wins instead; the two are deliberately
        // NOT simultaneous, so a selection never zooms the picture underneath it.
        let band = UIPanGestureRecognizer(target: self, action: #selector(handleRubberBand(_:)))
        band.minimumNumberOfTouches = 2
        band.maximumNumberOfTouches = 2
        addGestureRecognizer(band)
        // Long press opens the context menu. UIEditMenuInteraction, not UIContextMenuInteraction:
        // the latter lifts and blurs the whole view, which is exactly the kind of motion this
        // package exists to avoid.
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        press.minimumPressDuration = 0.45
        addGestureRecognizer(press)
        editMenuInteraction = UIEditMenuInteraction(delegate: self)
        addInteraction(editMenuInteraction!)
        #endif
    }

    private var hostingLayer: CALayer? {
        #if canImport(AppKit)
        return layer
        #else
        return layer
        #endif
    }

    private var contentScale: CGFloat {
        #if canImport(AppKit)
        return window?.backingScaleFactor ?? 2
        #else
        return window?.screen.scale ?? UIScreen.main.scale
        #endif
    }

    // MARK: - Layout

    #if canImport(AppKit)
    public override func layout() {
        super.layout()
        layoutLayers()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutLayers()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }
    #else
    public override func layoutSubviews() {
        super.layoutSubviews()
        layoutLayers()
    }
    #endif

    /// Layers the platform inserts on its own (the backing layer's content layer, Metal's
    /// drawable layer) arrive without our null-action table; sweep them every layout so no layer
    /// under this view can ever animate implicitly.
    private func disableImplicitActionsEverywhere() {
        func sweep(_ l: CALayer) {
            if !(l.actions?["position"] is NSNull) { l.actions = noImplicitActions }
            for s in l.sublayers ?? [] { sweep(s) }
        }
        if let root = hostingLayer { sweep(root) }
    }

    private func layoutLayers() {
        disableImplicitActionsEverywhere()
        defer { disableImplicitActionsEverywhere() }
        withoutImplicitAnimations {
            let scale = contentScale
            hostingLayer?.contentsScale = scale
            spectrogramLayer.frame = bounds
            spectrogramLayer.contentsScale = scale
            spectrogramLayer.drawableSize = CGSize(width: max(bounds.width * scale, 1),
                                                   height: max(bounds.height * scale, 1))
            overlayLayer.frame = bounds
            overlayLayer.contentsScale = scale
            if let host = hostingLayer { disableImplicitActionsRecursively(host) }
        }
        redraw()
    }

    // MARK: - Drawing

    /// Nulls the implicit actions of every layer in the tree, including the ones AppKit and
    /// CAMetalLayer create for themselves (CAMetalLayer grows a `ContentLayer` the first time it
    /// presents a drawable). Cheap — the tree is half a dozen layers — and it means no layer we
    /// do not own can animate behind our back.
    private func disableImplicitActionsRecursively(_ layer: CALayer) {
        layer.actions = noImplicitActions
        for sublayer in layer.sublayers ?? [] { disableImplicitActionsRecursively(sublayer) }
    }

    /// One synchronous frame: spectrogram, then the CoreGraphics layers, then the playhead.
    public func redraw() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        withoutImplicitAnimations {
            renderSpectrogram()
            if let host = hostingLayer { disableImplicitActionsRecursively(host) }
            #if canImport(AppKit)
            setNeedsDisplay(bounds)
            displayIfNeeded()
            #else
            setNeedsDisplay()
            #endif
            updatePlayhead()
        }
    }

    private func renderSpectrogram() {
        guard options.spectrogram, spectrogram != nil, let renderer = spectrogramRenderer else {
            spectrogramLayer.isHidden = true
            return
        }
        spectrogramLayer.isHidden = false
        let shading = SpectrogramShading(power: intensityPower,
                                         maxValue: Double(spectrogram?.maxValue() ?? 255),
                                         colormap: colormap)
        renderer.render(to: spectrogramLayer, viewport: viewport, shading: shading)
    }

    #if canImport(AppKit)
    public override func draw(_ dirtyRect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawContents(in: ctx)
    }
    #else
    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        drawContents(in: ctx)
    }
    #endif

    /// Paints everything the CoreGraphics pass owns into `ctx`. `flipped` is false for a plain
    /// bitmap context (the snapshot and the tests), true for a view's context.
    public func drawContents(in ctx: CGContext, flipped: Bool = true) {
        var r = renderer
        r.style = style
        r.options = options
        r.flipped = flipped
        // The spectrogram is its own layer underneath; only fill when it is not showing, so the
        // transcription is drawn over the matrix rather than over an opaque rectangle.
        if !options.spectrogram || spectrogram == nil {
            r.fillBackground(in: ctx, rect: bounds)
        }
        let shownRegion = pendingRegion ?? region
        r.draw(in: ctx, rect: bounds, viewport: viewport, cache: cache,
               melograph: options.melograph ? melograph : nil, selection: selection,
               region: shownRegion.map { min($0.0, $0.1)...max($0.0, $0.1) })
        // The handles, the rubber band and the tooltip are drawn in view coordinates, so in an
        // unflipped context they need the same flip the renderer applies to itself.
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: bounds.maxY + bounds.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        drawHandles(in: ctx)
        drawSelectionRect(in: ctx)
        ctx.restoreGState()
        drawTooltip(in: ctx, renderer: r)
    }

    private func drawHandles(in ctx: CGContext) {
        guard !dragHandles.isEmpty else { return }
        ctx.saveGState()
        for h in dragHandles {
            guard viewport.containsTime(h.time) else { continue }
            let p = CGPoint(x: viewport.x(forTime: h.time, in: bounds), y: viewport.y(forLogFreq: h.logFreq, in: bounds))
            let rect = CGRect(x: p.x - handleRadius, y: p.y - handleRadius, width: handleRadius * 2, height: handleRadius * 2)
            let selected = h.index == selectedHandleIndex
            let rr = selected ? rect.insetBy(dx: -2, dy: -2) : rect
            ctx.setFillColor(selected ? style.sectionStartColor : style.playheadColor)
            ctx.fillEllipse(in: rr)
            ctx.setStrokeColor(style.background)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: rr)
        }
        if let g = dragGhost {
            let rect = CGRect(x: g.x - handleRadius, y: g.y - handleRadius, width: handleRadius * 2, height: handleRadius * 2)
            ctx.setStrokeColor(style.playheadColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: rect)
        }
        ctx.restoreGState()
    }

    private func drawTooltip(in ctx: CGContext, renderer r: TimelineRenderer) {
        guard let text = tooltipText, !text.isEmpty else { return }
        let size = r.tooltipSize(text)
        let m = tooltipMargin
        let origin: CGPoint
        switch tooltipCorner {
        case .topLeading: origin = CGPoint(x: bounds.minX + m, y: bounds.minY + m)
        case .topTrailing: origin = CGPoint(x: bounds.maxX - m - size.width, y: bounds.minY + m)
        case .bottomLeading: origin = CGPoint(x: bounds.minX + m, y: bounds.maxY - m - size.height)
        case .bottomTrailing: origin = CGPoint(x: bounds.maxX - m - size.width, y: bounds.maxY - m - size.height)
        }
        r.drawTooltip(text, in: ctx, rect: CGRect(origin: origin, size: size))
    }

    /// Repaints the CoreGraphics content without touching the spectrogram or the playhead —
    /// what a hover or a drag needs.
    public func redrawContentsPublic() {
        guard bounds.width > 1 else { return }
        withoutImplicitAnimations {
            #if canImport(AppKit)
            setNeedsDisplay(bounds); displayIfNeeded()
            #else
            setNeedsDisplay()
            #endif
        }
    }

    private func drawSelectionRect(in ctx: CGContext) {
        guard let r = selectionRect else { return }
        ctx.saveGState()
        ctx.setFillColor(style.playheadColor.idtapWithAlpha(0.12))
        ctx.fill(r)
        ctx.setStrokeColor(style.playheadColor)
        ctx.setLineWidth(1)
        ctx.stroke(r)
        ctx.restoreGState()
    }

    /// Trajectory ids with at least one point inside the rectangle (view coordinates).
    public func trajectoryIDs(in rect: CGRect) -> [String] {
        guard let piece = displayPiece else { return [] }
        let t0 = viewport.time(forX: rect.minX, in: bounds), t1 = viewport.time(forX: rect.maxX, in: bounds)
        let lfTop = viewport.logFreq(forY: rect.minY, in: bounds), lfBottom = viewport.logFreq(forY: rect.maxY, in: bounds)
        let lfLo = min(lfTop, lfBottom), lfHi = max(lfTop, lfBottom)
        return piece.trajectories.filter { traj in
            !traj.isSilent && !options.hiddenTracks.contains(traj.track) &&
            traj.points.contains { $0.t >= t0 && $0.t <= t1 && $0.lf >= lfLo && $0.lf <= lfHi }
        }.map(\.id)
    }

    /// The handle under a view point, if any (within `handleRadius + 3`).
    public func handle(at point: CGPoint) -> DragHandle? {
        let r = handleRadius + 3
        for h in dragHandles {
            let p = CGPoint(x: viewport.x(forTime: h.time, in: bounds), y: viewport.y(forLogFreq: h.logFreq, in: bounds))
            if abs(p.x - point.x) <= r, abs(p.y - point.y) <= r { return h }
        }
        return nil
    }

    // MARK: - Playhead

    private func rebuildPlayhead() {
        defer { disableImplicitActionsEverywhere() }
        withoutImplicitAnimations {
            blockPlayheadLayer.backgroundColor = style.playheadColor.idtapWithAlpha(style.playheadAlpha)
            blockPlayheadLayer.isHidden = playheadStyle != .block
            for dot in dotLayers { dot.removeFromSuperlayer() }
            dotLayers.removeAll()
            lastDotTime = -.infinity
            lastBlockSecond = .nan
        }
        updatePlayhead()
    }

    /// The block playhead moves once per second, to `floor(time)`; the dotted playhead adds a
    /// line every `dotInterval` and fades it out. Nothing here interpolates a position.
    private func updatePlayhead() {
        defer { disableImplicitActionsEverywhere() }
        guard bounds.width > 1 else { return }
        switch playheadStyle {
        case .none:
            withoutImplicitAnimations { blockPlayheadLayer.isHidden = true }
        case .block:
            let second = playheadTime.rounded(.down)
            let visible = viewport.intersectsTimeRange(second, second + 1)
            withoutImplicitAnimations {
                blockPlayheadLayer.isHidden = !visible
                if visible {
                    let x0 = viewport.x(forTime: second, in: bounds)
                    let x1 = viewport.x(forTime: second + 1, in: bounds)
                    blockPlayheadLayer.frame = CGRect(x: x0, y: bounds.minY,
                                                      width: max(x1 - x0, 1), height: bounds.height)
                }
            }
            lastBlockSecond = second
        case .dotted:
            withoutImplicitAnimations { blockPlayheadLayer.isHidden = true }
            emitDotIfDue()
        }
        followPlayheadIfNeeded()
    }

    private func emitDotIfDue() {
        guard playheadTime >= lastDotTime + dotInterval || playheadTime < lastDotTime else { return }
        lastDotTime = playheadTime
        guard viewport.containsTime(playheadTime) else { return }
        let dot = CALayer()
        dot.actions = noImplicitActions
        dot.backgroundColor = style.playheadColor
        dot.frame = CGRect(x: viewport.x(forTime: playheadTime, in: bounds), y: bounds.minY,
                           width: 1, height: bounds.height)
        withoutImplicitAnimations {
            overlayLayer.addSublayer(dot)
            if let host = hostingLayer { disableImplicitActionsRecursively(host) }
        }
        dotLayers.append(dot)
        // The one animation in this file: opacity only, nothing moves.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = dotFadeDuration
        fade.isRemovedOnCompletion = false
        fade.fillMode = .forwards
        dot.add(fade, forKey: "fade")
        // Retire the oldest lines rather than growing the layer tree forever.
        let maxDots = max(Int(dotFadeDuration / max(dotInterval, 0.01)) + 2, 4)
        while dotLayers.count > maxDots {
            let old = dotLayers.removeFirst()
            withoutImplicitAnimations { old.removeFromSuperlayer() }
        }
    }

    /// One quantised jump when the playhead leaves the window — never a scroll that tracks it.
    private func followPlayheadIfNeeded() {
        guard followsPlayhead, !viewport.containsTime(playheadTime) else { return }
        setViewport(viewport.centered(onTime: playheadTime, limits: limits))
    }

    // MARK: - Navigation

    private func setViewport(_ new: Viewport) {
        guard new != viewport else { return }
        viewport = new
        onViewportChange?(new)
    }

    /// Move by a fraction of the visible span (default `stepScrollFraction`, the web app's 0.85).
    public func stepScroll(fraction: Double? = nil) {
        setViewport(viewport.scrolled(byFraction: fraction ?? stepScrollFraction, limits: limits))
    }

    public func stepScrollVertical(fraction: Double? = nil) {
        setViewport(viewport.scrolledVertically(byFraction: fraction ?? stepScrollFraction, limits: limits))
    }

    /// Zoom time around a musical time (default: the centre of the window).
    public func zoom(byFactor factor: Double, around anchor: Double? = nil) {
        let a = anchor ?? (viewport.timeStart + viewport.timeSpan / 2)
        setViewport(viewport.zoomedTime(byFactor: factor, around: a, limits: limits))
    }

    public func zoomPitch(byFactor factor: Double, around anchor: Double? = nil) {
        let a = anchor ?? (viewport.logFreqMin + viewport.logFreqSpan / 2)
        setViewport(viewport.zoomedLogFreq(byFactor: factor, around: a, limits: limits))
    }

    public func centerOn(time: Double) {
        setViewport(viewport.centered(onTime: time, limits: limits))
    }

    public func centerOn(logFreq: Double) {
        setViewport(viewport.centered(onLogFreq: logFreq, limits: limits))
    }

    public func setPlayhead(time: Double) {
        playheadTime = time
    }

    // MARK: - Hit testing

    public func trajectory(at point: CGPoint) -> DisplayTrajectory? {
        guard let cache else { return nil }
        var tester = TimelineHitTester(hitWidth: style.hitWidth)
        tester.hiddenTracks = options.hiddenTracks
        return tester.trajectory(at: point, in: bounds, viewport: viewport, cache: cache)
    }

    public func marker(at point: CGPoint) -> DisplayMarker? {
        guard let cache else { return nil }
        var tester = TimelineHitTester(hitWidth: style.hitWidth)
        tester.hiddenTracks = options.hiddenTracks
        return tester.marker(at: point, in: bounds, viewport: viewport, cache: cache)
    }

    /// (musical time, log2 Hz) under a point in view coordinates.
    public func coordinates(at point: CGPoint) -> (time: Double, logFreq: Double) {
        (viewport.time(forX: point.x, in: bounds), viewport.logFreq(forY: point.y, in: bounds))
    }

    // MARK: - Region dragging

    /// Whether a plain press here would start a region drag (the tests drive the drag directly
    /// and ask this first, exactly as the event handlers do).
    func shouldStartRegionDragForTesting(at point: CGPoint) -> Bool {
        shouldStartRegionDrag(at: point, shiftHeld: false) && trajectory(at: point) == nil
    }

    /// True when a press at `point` should start a region drag rather than a click.
    private func shouldStartRegionDrag(at point: CGPoint, shiftHeld: Bool) -> Bool {
        regionMode && !shiftHeld && onRegionChange != nil && handle(at: point) == nil
    }

    /// Region dragging is public so the app (and the tests) can drive it without synthesising
    /// platform events — an iPad toolbar button that starts a region, say.
    public func beginRegionDrag(at point: CGPoint) {
        regionDragStart = point
        let t = viewport.time(forX: point.x, in: bounds)
        pendingRegion = (t, t)
        redrawContentsPublic()
    }

    public func updateRegionDrag(to point: CGPoint) {
        guard let start = regionDragStart else { return }
        pendingRegion = (viewport.time(forX: start.x, in: bounds), viewport.time(forX: point.x, in: bounds))
        redrawContentsPublic()
    }

    /// Ends a region drag. A press that never really moved clears the region instead of making
    /// a zero-length one.
    public func endRegionDrag(at point: CGPoint, cancelled: Bool = false) {
        guard let start = regionDragStart else { return }
        regionDragStart = nil
        pendingRegion = nil
        guard !cancelled else { redrawContentsPublic(); return }
        if abs(point.x - start.x) < 3 {
            region = nil
            onRegionChange?(nil)
        } else {
            let a = viewport.time(forX: start.x, in: bounds)
            let b = viewport.time(forX: point.x, in: bounds)
            let r = (min(a, b), max(a, b))
            region = r
            onRegionChange?(r)
        }
        redraw()
    }

    /// Hit-test a point and fire the matching callback, as a click would.
    public func performClick(at point: CGPoint) { handleClick(at: point) }

    private func handleClick(at point: CGPoint) {
        if let traj = trajectory(at: point) { onTrajectoryClick?(traj); return }
        if let marker = marker(at: point) { onMarkerClick?(marker); return }
        let c = coordinates(at: point)
        onBackgroundClick?(c.time, c.logFreq)
    }

    /// Accumulates a scroll delta and takes one quantised step when it crosses the threshold.
    /// Exposed so the tests (and the SwiftUI wrapper) can drive it without synthesising events.
    public func accumulateScroll(dx: CGFloat, dy: CGFloat) {
        scrollAccumulator += dx
        verticalScrollAccumulator += dy
        while abs(scrollAccumulator) >= wheelStepThreshold {
            let sign: Double = scrollAccumulator > 0 ? 1 : -1
            scrollAccumulator -= CGFloat(sign) * wheelStepThreshold
            setViewport(viewport.scrolled(byFraction: sign * wheelStepFraction, limits: limits))
        }
        while abs(verticalScrollAccumulator) >= wheelStepThreshold {
            let sign: Double = verticalScrollAccumulator > 0 ? 1 : -1
            verticalScrollAccumulator -= CGFloat(sign) * wheelStepThreshold
            setViewport(viewport.scrolledVertically(byFraction: sign * wheelStepFraction, limits: limits))
        }
    }

    public func accumulateMagnification(_ delta: CGFloat, around point: CGPoint?) {
        pinchAccumulator += delta
        while abs(pinchAccumulator) >= pinchStepThreshold {
            let sign: Double = pinchAccumulator > 0 ? 1 : -1
            pinchAccumulator -= CGFloat(sign) * pinchStepThreshold
            let factor = sign > 0 ? zoomStepFactor : 1 / zoomStepFactor
            let anchor = point.map { viewport.time(forX: $0.x, in: bounds) }
            zoom(byFactor: factor, around: anchor)
        }
    }

    public func resetGestureAccumulators() {
        scrollAccumulator = 0
        verticalScrollAccumulator = 0
        pinchAccumulator = 0
    }

    // MARK: - Events

    #if canImport(AppKit)
    public override func scrollWheel(with event: NSEvent) {
        // Deliberately ignores momentum phases: a flick must not keep moving the picture.
        if event.momentumPhase != [] { return }
        accumulateScroll(dx: -event.scrollingDeltaX, dy: -event.scrollingDeltaY)
        if event.phase == .ended || event.phase == .cancelled { resetGestureAccumulators() }
    }

    public override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        accumulateMagnification(-event.magnification, around: point)
        if event.phase == .ended || event.phase == .cancelled { resetGestureAccumulators() }
    }

    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let h = handle(at: p) {
            draggingHandle = h
            dragStart = p
            dragGhost = p
            return
        }
        if event.modifierFlags.contains(.shift), trajectory(at: p) == nil, onSelectionRect != nil {
            selectionRectStart = p
            selectionRect = CGRect(origin: p, size: .zero)
            return
        }
        if shouldStartRegionDrag(at: p, shiftHeld: event.modifierFlags.contains(.shift)),
           trajectory(at: p) == nil {
            beginRegionDrag(at: p)
            return
        }
        handleClick(at: p)
    }

    public override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if regionDragStart != nil {
            updateRegionDrag(to: p)
            return
        }
        if let s0 = selectionRectStart {
            selectionRect = CGRect(x: min(s0.x, p.x), y: min(s0.y, p.y), width: abs(p.x - s0.x), height: abs(p.y - s0.y))
            withoutImplicitAnimations { setNeedsDisplay(bounds); displayIfNeeded() }
            return
        }
        guard draggingHandle != nil else { return }
        dragGhost = p
        withoutImplicitAnimations {
            setNeedsDisplay(bounds)
            displayIfNeeded()
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if regionDragStart != nil {
            endRegionDrag(at: convert(event.locationInWindow, from: nil))
            return
        }
        if selectionRectStart != nil {
            let r = selectionRect ?? .zero
            selectionRectStart = nil
            selectionRect = nil
            let ids = trajectoryIDs(in: r)
            onSelectionRect?(ids, event.modifierFlags.contains(.command))
            redraw()
            return
        }
        guard let h = draggingHandle else { return }
        let p = convert(event.locationInWindow, from: nil)
        let start = dragStart
        draggingHandle = nil
        dragStart = nil
        dragGhost = nil
        if let s0 = start, abs(s0.x - p.x) < 3, abs(s0.y - p.y) < 3 {
            onHandleClick?(h)
        } else {
            let c = coordinates(at: p)
            onHandleDragEnd?(h, c.time, c.logFreq)
        }
        redraw()
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard let onContextMenu else { return }
        let p = convert(event.locationInWindow, from: nil)
        let c = coordinates(at: p)
        let items = onContextMenu(trajectory(at: p), marker(at: p), c.time, c.logFreq)
        guard !items.isEmpty else { return }
        let menu = buildMenu(items)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private let contextMenuTarget = ContextMenuTarget()

    private func buildMenu(_ items: [ContextMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if item.isSeparator { menu.addItem(.separator()); continue }
            let mi = NSMenuItem(title: item.title, action: #selector(ContextMenuTarget.fire(_:)), keyEquivalent: "")
            mi.target = contextMenuTarget
            mi.isEnabled = item.isEnabled
            mi.state = item.isChecked ? .on : .off
            mi.representedObject = ContextMenuTarget.Box(item.action)
            if let children = item.children {
                mi.submenu = buildMenu(children)
                mi.action = nil
            }
            menu.addItem(mi)
        }
        return menu
    }

    public override func mouseMoved(with event: NSEvent) {
        guard let onHover else { return }
        let p = convert(event.locationInWindow, from: nil)
        let c = coordinates(at: p)
        onHover(c.time, c.logFreq, trajectory(at: p))
    }

    public override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: stepScroll(fraction: -stepScrollFraction)   // left
        case 124: stepScroll(fraction: stepScrollFraction)    // right
        case 125: stepScrollVertical(fraction: -stepScrollFraction)  // down
        case 126: stepScrollVertical(fraction: stepScrollFraction)   // up
        default: super.keyDown(with: event)
        }
    }
    #endif

    #if canImport(UIKit)
    private var lastPanTranslation: CGPoint = .zero

    /// One finger. If it starts on a drag handle it drags that handle (ghost only, applied on
    /// release, exactly like the Mac); otherwise it accumulates into quantised scroll steps.
    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            lastPanTranslation = .zero
            if let h = handle(at: p) {
                draggingHandle = h
                dragStart = p
                dragGhost = p
                redrawContents()
            } else if shouldStartRegionDrag(at: p, shiftHeld: false) {
                beginRegionDrag(at: p)
            }
        case .changed:
            if draggingHandle != nil {
                dragGhost = p
                redrawContents()
                return
            }
            if regionDragStart != nil {
                updateRegionDrag(to: p)
                return
            }
            let t = g.translation(in: self)
            accumulateScroll(dx: -(t.x - lastPanTranslation.x), dy: -(t.y - lastPanTranslation.y))
            lastPanTranslation = t
        case .ended, .cancelled, .failed:
            if regionDragStart != nil {
                endRegionDrag(at: p, cancelled: g.state != .ended)
                resetGestureAccumulators()
                lastPanTranslation = .zero
                return
            }
            if let h = draggingHandle {
                let start = dragStart
                draggingHandle = nil
                dragStart = nil
                dragGhost = nil
                if g.state == .ended {
                    if let s0 = start, abs(s0.x - p.x) < 6, abs(s0.y - p.y) < 6 {
                        onHandleClick?(h)
                    } else {
                        let c = coordinates(at: p)
                        onHandleDragEnd?(h, c.time, c.logFreq)
                    }
                }
                redraw()
            }
            // No velocity, no deceleration: the picture stops when the finger stops.
            resetGestureAccumulators()
            lastPanTranslation = .zero
        default:
            break
        }
    }

    /// Two fingers dragged together: the rubber band.
    @objc private func handleRubberBand(_ g: UIPanGestureRecognizer) {
        guard onSelectionRect != nil else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            selectionRectStart = p
            selectionRect = CGRect(origin: p, size: .zero)
            redrawContents()
        case .changed:
            guard let s0 = selectionRectStart else { return }
            selectionRect = CGRect(x: min(s0.x, p.x), y: min(s0.y, p.y),
                                   width: abs(p.x - s0.x), height: abs(p.y - s0.y))
            redrawContents()
        case .ended, .cancelled, .failed:
            let r = selectionRect ?? .zero
            let wasDragging = selectionRectStart != nil
            selectionRectStart = nil
            selectionRect = nil
            if wasDragging, g.state == .ended, r.width > 2 || r.height > 2 {
                // No command key on iPad: a second band replaces the selection. The app adds a
                // toggle if it wants union.
                onSelectionRect?(trajectoryIDs(in: r), false)
            }
            redraw()
        default:
            break
        }
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let onContextMenu else { return }
        let p = g.location(in: self)
        let c = coordinates(at: p)
        let items = onContextMenu(trajectory(at: p), marker(at: p), c.time, c.logFreq)
        guard !items.isEmpty, let interaction = editMenuInteraction else { return }
        pendingContextMenuItems = items
        interaction.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: p))
    }

    /// Redraws the CoreGraphics content only — used while a finger is down, where the
    /// spectrogram and the playhead have not changed.
    private func redrawContents() {
        withoutImplicitAnimations { setNeedsDisplay() }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            resetGestureAccumulators()
        case .changed:
            accumulateMagnification(g.scale - 1, around: g.location(in: self))
            g.scale = 1
        case .ended, .cancelled, .failed:
            resetGestureAccumulators()
        default:
            break
        }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if let h = handle(at: p) { onHandleClick?(h); return }
        handleClick(at: p)
    }

    /// ContextMenuItem → UIMenu. Separators become inline sections, which is how UIKit spells
    /// them; children become submenus.
    func uiMenu(from items: [ContextMenuItem], title: String = "") -> UIMenu {
        var sections: [[ContextMenuItem]] = [[]]
        for item in items {
            if item.isSeparator { sections.append([]) } else { sections[sections.count - 1].append(item) }
        }
        let groups: [UIMenuElement] = sections.filter { !$0.isEmpty }.map { section in
            let elements: [UIMenuElement] = section.map { item in
                if let children = item.children {
                    return uiMenu(from: children, title: item.title)
                }
                let action = UIAction(title: item.title,
                                      attributes: item.isEnabled ? [] : [.disabled],
                                      state: item.isChecked ? .on : .off) { _ in item.action() }
                return action
            }
            return UIMenu(title: "", options: [.displayInline], children: elements)
        }
        return UIMenu(title: title, children: groups)
    }
    #endif
}

#if canImport(UIKit)
extension TimelineView: UIEditMenuInteractionDelegate {
    public func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                    menuFor configuration: UIEditMenuConfiguration,
                                    suggestedActions: [UIMenuElement]) -> UIMenu? {
        // The suggested actions are the system's text ones; this view has no text to act on.
        let items = pendingContextMenuItems
        pendingContextMenuItems = []
        guard !items.isEmpty else { return nil }
        return uiMenu(from: items)
    }
}
#endif


#if canImport(AppKit)
final class ContextMenuTarget: NSObject {
    final class Box { let action: () -> Void; init(_ a: @escaping () -> Void) { action = a } }
    @objc func fire(_ sender: NSMenuItem) { (sender.representedObject as? Box)?.action() }
}
#endif
