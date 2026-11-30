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
import Metal
import QuartzCore

#if canImport(AppKit)
import AppKit
public typealias TimelinePlatformView = NSView
#elseif canImport(UIKit)
import UIKit
public typealias TimelinePlatformView = UIView
#endif

/// Counters for the performance harness (IDTAP_PERF_TEST): how often each part of the canvas
/// draws and how long it takes. A few additions per frame; always on.
public enum CanvasPerf {
    public struct Counter: Sendable {
        public var count = 0
        public var seconds = 0.0
        public init() {}
        public var ms: Double { seconds * 1000 }
        public var msEach: Double { count > 0 ? seconds * 1000 / Double(count) : 0 }
        mutating func add(since t0: CFAbsoluteTime) { count += 1; seconds += CFAbsoluteTimeGetCurrent() - t0 }
    }
    /// The Core Graphics pass over the plot (trajectories, markers, labels, handles, plates).
    @MainActor public static var plot = Counter()
    /// The Metal spectrogram pass.
    @MainActor public static var spectrogram = Counter()
    /// The ruler and the pitch axis.
    @MainActor public static var axes = Counter()
    /// DisplayCache builds (one per new DisplayPiece).
    @MainActor public static var cacheBuilds = Counter()
    @MainActor public static func reset() { plot = Counter(); spectrogram = Counter(); axes = Counter(); cacheBuilds = Counter() }
}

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
            let t0 = CFAbsoluteTimeGetCurrent()
            cache = displayPiece.map { DisplayCache(piece: $0) }
            CanvasPerf.cacheBuilds.add(since: t0)
            limits.duration = displayPiece?.duration ?? limits.duration
            setNeedsRedraw()
        }
    }
    public private(set) var cache: DisplayCache?

    public var spectrogram: SpectrogramData? {
        didSet {
            spectrogramRenderer?.setData(spectrogram)
            // Once per matrix: a redraw (every scroll step) must not rescan tens of MB.
            spectrogramMax = Double(spectrogram?.maxValue() ?? 255)
            setNeedsRedraw(spectrogram: true)
        }
    }
    private var spectrogramMax: Double = 255
    public var melograph: MelographData? { didSet { setNeedsRedraw() } }
    public var selection: Set<String> = [] { didSet { setNeedsRedraw() } }
    /// Highlight Trajs: the trajectories under the playhead, drawn in the playing colour.
    public var playingTrajectories: Set<String> = [] { didSet { if playingTrajectories != oldValue { setNeedsRedraw() } } }
    /// Control points to draw for the selected trajectory; dragging one and releasing calls
    /// `onHandleDragEnd`. Nothing moves until release except a hollow ghost under the pointer.
    public var dragHandles: [DragHandle] = [] { didSet { setNeedsRedraw() } }
    public var handleRadius: CGFloat = 5
    public var onHandleDragEnd: ((DragHandle, Double, Double) -> Void)?
    /// Called as a handle is dragged, with the pointer's (time, logFreq), so the app can show
    /// the edit live; `onHandleDragEnd` still commits it on release.
    public var onHandleDragMove: ((DragHandle, Double, Double) -> Void)?
    /// A press-and-release on a handle without movement.
    public var onHandleClick: ((DragHandle) -> Void)?
    /// Right-click: the app returns the items for what is under the pointer (trajectory, marker,
    /// or nothing) at (time, logFreq). Empty means no menu.
    public var onContextMenu: ((DisplayTrajectory?, DisplayMarker?, Double, Double) -> [ContextMenuItem])?
    /// Index of the handle drawn emphasised (the app's selected dot).
    public var selectedHandleIndex: Int? { didSet { setNeedsRedraw() } }
    private var draggingHandle: DragHandle?
    private var dragStart: CGPoint?
    private var dragGhost: CGPoint?
    /// Rubber-band selection: shift-drag on the background. Reports the ids of trajectories
    /// with any point inside the rectangle.
    public var onSelectionRect: (([String], Bool) -> Void)?
    private var selectionRectStart: CGPoint?
    private var selectionRect: CGRect?
    /// When true (the app's Select mode) a plain drag on the background rubber-bands the
    /// selection too, not only a shift-drag. A press that never moves 3 pt is still a click.
    public var plainDragSelects = false
    /// The rubber band of a plain drag has not yet moved far enough to be a drag.
    private var selectionRectIsPlainPress = false
    /// Freehand drawing (the app's Draw ▸ Curve): a drag draws a stroke, and on release the
    /// stroke's key points (simplified to within `freehandTolerance` pt, left to right) are
    /// reported as (time, log2 frequency). A press without a drag is an ordinary click.
    public var freehandDraws = false
    public var freehandTolerance: CGFloat = 3
    public var onFreehandStroke: (([(time: Double, logFreq: Double)]) -> Void)?
    private var freehandPoints: [CGPoint] = []
    /// Draw: the free ends of trajectories (nothing sounding right after them). A drag from one
    /// sketches the next trajectory from there; it is reported with the end it started from.
    public var strokeAnchors: [SIMDPoint] = [] { didSet { if strokeAnchors != oldValue { redrawContentsPublic() } } }
    public var onAnchoredStroke: ((SIMDPoint, [(time: Double, logFreq: Double)]) -> Void)?
    /// Escape with the canvas focused (#22): leave the mode and drop what's pending. The menu's
    /// Escape item usually gets the key first; this covers the times it doesn't.
    public var onEscape: (() -> Void)?
    public var strokeAnchorRadius: CGFloat = 8
    private var freehandAnchor: SIMDPoint?

    /// The nearest free end within `strokeAnchorRadius` of a view point.
    public func strokeAnchor(at point: CGPoint) -> SIMDPoint? {
        guard onAnchoredStroke != nil else { return nil }
        var best: (SIMDPoint, CGFloat)?
        for a in strokeAnchors {
            let q = CGPoint(x: viewport.x(forTime: a.t, in: bounds), y: viewport.y(forLogFreq: a.lf, in: bounds))
            let d = hypot(q.x - point.x, q.y - point.y)
            if d <= strokeAnchorRadius, best == nil || d < best!.1 { best = (a, d) }
        }
        return best?.0
    }
    private let freehandLayer = CAShapeLayer()
    /// The loop / speed region, in musical time. Set by the app, or by a drag when
    /// `regionMode` is on (or a drag on the TimeAxisView, which reports through its own
    /// `onRegionChange`).
    public var region: (Double, Double)? {
        didSet { if !idtapRegionsEqual(region, oldValue) { setNeedsRedraw() } }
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
        didSet { if tooltipText != oldValue { redrawPlates() } }
    }
    public enum TooltipCorner: Sendable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing
        /// The diagonally opposite corner — where the pinned legend goes by default, so it can
        /// never collide with the hover plate.
        public var opposite: TooltipCorner {
            switch self {
            case .topLeading: return .bottomTrailing
            case .topTrailing: return .bottomLeading
            case .bottomLeading: return .topTrailing
            case .bottomTrailing: return .topLeading
            }
        }
    }
    public var tooltipCorner: TooltipCorner = .topTrailing
    public var tooltipMargin: CGFloat = 8
    /// A second, pinned plate: a legend, the region's length, whatever should stay put while the
    /// hover string comes and goes. Defaults to the corner opposite `tooltipCorner`.
    public var legendText: String? {
        didSet { if legendText != oldValue { redrawPlates() } }
    }
    public var legendCorner: TooltipCorner?
    /// Draw-mode preview: the shape the user is building, drawn as a static dashed polyline.
    /// Set it as the points change; it never follows the pointer on its own.
    public var pendingPoints: [SIMDPoint] = [] {
        didSet { if pendingPoints != oldValue { redrawContentsPublic() } }
    }
    /// Hit radius for a drag handle on a touch screen — at least half a 44 pt target.
    public var touchHandleRadius: CGFloat = 22
    /// Trajectory hit width on a touch screen (the pointer width is `style.hitWidth`).
    public var touchHitWidth: CGFloat = 22
    /// How close to a region edge counts as grabbing it (12 pt, as on the ruler; the pointer
    /// shows the resize arrows there).
    public var regionEdgeGrabWidth: CGFloat = 12
    public var touchRegionEdgeGrabWidth: CGFloat = 22
    /// Which region edge a drag is moving, if any.
    public enum RegionEdge: Sendable { case lower, upper }
    private var draggingRegionEdge: RegionEdge?
    private var regionEdgeGhost: Double?
    /// True while the whole region is being dragged by its middle.
    private var draggingRegionBody = false
    private var regionBodyGrabOffset: Double = 0
    private var regionBodyGhost: (Double, Double)?
    #if canImport(UIKit)
    private var editMenuInteraction: UIEditMenuInteraction?
    fileprivate var pendingContextMenuItems: [ContextMenuItem] = []
    #endif

    // MARK: - Viewport

    public var limits = ViewportLimits(duration: 0)
    public var viewport = Viewport(timeStart: 0, timeEnd: 60,
                                   logFreqMin: log2(75), logFreqMax: log2(2400)) {
        didSet { if viewport != oldValue { setNeedsRedraw(spectrogram: true) } }
    }

    /// The web app's `horizontalMoveGraph` default.
    public var stepScrollFraction: Double = 0.85
    /// Trackpad and touch pan: accumulate this many points of finger travel before taking one
    /// step of `wheelStepFraction` of the visible span. No per-event translation, ever, but the
    /// steps are small (1/40 of the view per 5 pt, the same speed as the old quarter view per
    /// 50 pt), so a swipe moves in many small steps rather than a few jumps of a quarter
    /// screen (issue #12).
    public var wheelStepThreshold: CGFloat = 5
    /// When false, scroll-wheel and trackpad scrolling are ignored entirely (default), so
    /// the picture only moves through explicit steps: keys, axis clicks, the overview strip.
    public var wheelScrollingEnabled = false
    /// Off (default): a trackpad moves the picture with your fingers on both axes, and a pinch
    /// zooms with them (spread: in; pinch together: out), whatever the Mac's natural-scrolling
    /// setting. On: all three go the other way (the mouse wheel flips too).
    public var reverseWheelDirection = false
    /// For modes that place something at a time (phrase divisions, chikaris): a dashed line
    /// follows the pointer to show where a click lands, and a click on a curve counts as a
    /// click on the background, so the curves do not get in the way. A click on a marker still
    /// goes to the marker (that is how a division is removed); over one the line hides.
    public var placesTimes = false {
        didSet { if !placesTimes { timeGuideLayer.isHidden = true } }
    }
    private let timeGuideLayer = CAShapeLayer()
    /// Maps the pointer's time to where the click would really land (nil: hide the guide).
    public var timeGuideSnap: ((Double) -> Double?)?
    public var wheelStepFraction: Double = 1.0 / 40
    /// One notch of a mouse wheel (which reports lines, not points): this fraction of the view.
    public var mouseWheelNotchFraction: Double = 0.25
    /// Pinch: accumulate this much magnification before one discrete zoom step of this factor.
    public var pinchStepThreshold: CGFloat = 0.12
    public var zoomStepFactor: Double = 0.8

    // MARK: - Playhead

    /// Only a playhead that moved can pull the viewport after it (`followsPlayhead`); a redraw
    /// or a viewport change never does, so the view can be navigated away from a paused playhead.
    public var playheadTime: Double = 0 { didSet { updatePlayhead(follow: playheadTime != oldValue) } }
    public var playheadStyle: PlayheadStyle = .block { didSet { rebuildPlayhead() } }
    /// Seconds between dotted-playhead lines, and how long each takes to fade out.
    public var dotInterval: Double = 0.25
    public var dotFadeDuration: Double = 1.0
    /// When true the viewport steps forward once the playhead leaves it (one jump, no follow).
    public var followsPlayhead = false

    // MARK: - Appearance

    public var style = CanvasStyle() { didSet { rebuildPlayhead(); setNeedsRedraw(spectrogram: true); redrawPlates() } }
    public var options = DisplayOptions() { didSet { setNeedsRedraw(spectrogram: true) } }
    public var colormap: Colormap = .viridis { didSet { setNeedsRedraw(spectrogram: true) } }
    /// The spectrogram worker's intensity exponent.
    public var intensityPower: Double = 1 { didSet { setNeedsRedraw(spectrogram: true) } }

    // MARK: - Callbacks

    public var onTrajectoryClick: ((DisplayTrajectory) -> Void)?
    /// A double-click on a trajectory's line (not on a dot), with where it landed.
    public var onTrajectoryDoubleClick: ((DisplayTrajectory, Double, Double) -> Void)?
    public var onMarkerClick: ((DisplayMarker) -> Void)?
    /// (time, log2 Hz) of a click that hit nothing.
    public var onBackgroundClick: ((Double, Double) -> Void)?
    /// (time, log2 Hz, trajectory under the pointer) — macOS only.
    public var onHover: ((Double, Double, DisplayTrajectory?) -> Void)?
    /// Fired after any viewport change the view made itself (scroll, zoom, follow).
    public var onViewportChange: ((Viewport) -> Void)?

    // MARK: - Internals

    private let spectrogramLayer = CAMetalLayer()
    /// The CoreGraphics pass (melograph, transcription, markers, handles, plates). A sublayer
    /// of its own, ordered above the Metal spectrogram: the view's own backing contents would
    /// sit BELOW every sublayer, which hid the transcription whenever a spectrogram was shown.
    private let contentLayer = CALayer()
    /// Test hook: the layer the CoreGraphics pass draws into.
    public var contentLayerForTesting: CALayer? { contentLayer }
    private let overlayLayer = CALayer()
    private let blockPlayheadLayer = CALayer()
    /// A crisp line at the playhead's exact time while playback is paused, so a click or a seek
    /// shows where the playhead is (the block covers a whole second; dotted lines fade out).
    private let playheadLineLayer = CALayer()
    /// Set by the host while playback is paused. Ignored for `.none`.
    public var showsPausedPlayheadLine = false { didSet { if showsPausedPlayheadLine != oldValue { updatePlayhead() } } }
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

        contentLayer.actions = noImplicitActions
        contentDelegate.view = self
        contentLayer.delegate = contentDelegate
        contentLayer.needsDisplayOnBoundsChange = true
        hostLayer.addSublayer(contentLayer)

        overlayLayer.actions = noImplicitActions
        hostLayer.addSublayer(overlayLayer)

        blockPlayheadLayer.actions = noImplicitActions
        blockPlayheadLayer.backgroundColor = style.playheadColor.idtapWithAlpha(style.playheadAlpha)
        blockPlayheadLayer.isHidden = true
        overlayLayer.addSublayer(blockPlayheadLayer)
        playheadLineLayer.actions = noImplicitActions
        playheadLineLayer.isHidden = true
        overlayLayer.addSublayer(playheadLineLayer)
        timeGuideLayer.actions = noImplicitActions
        timeGuideLayer.isHidden = true
        timeGuideLayer.lineWidth = 1.5
        timeGuideLayer.lineDashPattern = [5, 4]
        timeGuideLayer.fillColor = nil
        overlayLayer.addSublayer(timeGuideLayer)
        freehandLayer.actions = noImplicitActions
        freehandLayer.isHidden = true
        freehandLayer.lineWidth = 2
        freehandLayer.fillColor = nil
        freehandLayer.lineCap = .round
        freehandLayer.lineJoin = .round
        overlayLayer.addSublayer(freehandLayer)
        plateLayer.actions = noImplicitActions
        plateDelegate.view = self
        plateLayer.delegate = plateDelegate
        plateLayer.needsDisplayOnBoundsChange = true
        overlayLayer.addSublayer(plateLayer)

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
            contentLayer.frame = bounds
            contentLayer.contentsScale = scale
            overlayLayer.frame = bounds
            overlayLayer.contentsScale = scale
            plateLayer.frame = bounds
            plateLayer.contentsScale = scale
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

    /// Redraws so far and the time spent in them, for performance checks (IDTAP_PERF_TEST).
    @MainActor public static var redrawStats = (count: 0, seconds: 0.0)

    /// One synchronous frame: spectrogram, then the CoreGraphics layers, then the playhead.
    public func redraw() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let started = CFAbsoluteTimeGetCurrent()
        defer {
            Self.redrawStats.count += 1
            Self.redrawStats.seconds += CFAbsoluteTimeGetCurrent() - started
        }
        withoutImplicitAnimations {
            renderSpectrogram()
            spectrogramStale = false
            if let host = hostingLayer { disableImplicitActionsRecursively(host) }
            contentLayer.setNeedsDisplay()
            contentLayer.displayIfNeeded()
            updatePlayhead()
        }
    }

    /// The spectrogram no longer matches what it shows (view, matrix, shading, size).
    private var spectrogramStale = true

    /// What a property change asks for (issue #9). The plot is marked and painted once when
    /// Core Animation commits the frame, however many properties changed in between: one
    /// SwiftUI update sets the piece, the selection and the handles one after another, and each
    /// used to repaint the whole plot. The spectrogram renders at once, but only when what it
    /// shows changed; it presents with the transaction, so it and the plot still land in the
    /// same frame.
    private func setNeedsRedraw(spectrogram: Bool = false) {
        if spectrogram { spectrogramStale = true }
        guard bounds.width > 1, bounds.height > 1 else { return }
        withoutImplicitAnimations {
            if spectrogramStale {
                renderSpectrogram()
                spectrogramStale = false
                if let host = hostingLayer { disableImplicitActionsRecursively(host) }
            }
            contentLayer.setNeedsDisplay()
            updatePlayhead()
        }
    }

    private func renderSpectrogram() {
        guard options.spectrogram, spectrogram != nil, let renderer = spectrogramRenderer else {
            spectrogramLayer.isHidden = true
            return
        }
        spectrogramLayer.isHidden = false
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { CanvasPerf.spectrogram.add(since: t0) }
        let shading = SpectrogramShading(power: intensityPower,
                                         maxValue: spectrogramMax,
                                         colormap: colormap)
        renderer.render(to: spectrogramLayer, viewport: viewport, shading: shading)
    }

    /// The picture as the screen shows it, spectrogram included, at `scale` pixels per point.
    /// A window snapshot (`cacheDisplay`) cannot see into a CAMetalLayer and paints it black, so
    /// the snapshot tool pastes this over the timeline's frame instead.
    public func snapshotImage(scale: CGFloat = 2) -> CGImage? {
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        if options.spectrogram, let data = spectrogram, let renderer = spectrogramRenderer {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h,
                                                                mipmapped: false)
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .shared
            if let tex = renderer.device.makeTexture(descriptor: desc),
               renderer.render(into: tex, viewport: viewport,
                               shading: SpectrogramShading(power: intensityPower, maxValue: spectrogramMax,
                                                           colormap: colormap),
                               clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)),
               let pixels = ctx.data {
                // Metal's row 0 is the top, as is a CGContext's backing store.
                tex.getBytes(pixels, bytesPerRow: ctx.bytesPerRow,
                             from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
        }
        // Layer rendering expects a top-left origin, like the view.
        contentLayer.displayIfNeeded()
        plateLayer.displayIfNeeded()
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        contentLayer.render(in: ctx)
        overlayLayer.render(in: ctx)   // the playhead layers are its sublayers
        return ctx.makeImage()
    }

    /// Delegate for `contentLayer`. Core Animation hands a layer delegate a top-left-origin
    /// context, so the renderer draws in view coordinates directly. `isGeometryFlipped` must NOT
    /// be set on this layer: it flipped the context a second time and mirrored the whole
    /// picture, so pitch fell where it should rise (OrientationTests covers this).
    private let contentDelegate = ContentLayerDelegate()
    fileprivate final class ContentLayerDelegate: NSObject, CALayerDelegate {
        weak var view: TimelineView?
        func draw(_ layer: CALayer, in ctx: CGContext) {
            guard let view else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            view.drawContents(in: ctx, flipped: true, textMatrixFlipped: true, plates: false)
            MainActor.assumeIsolated { CanvasPerf.plot.add(since: t0) }
        }
        func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
    }

    /// The hover plate and the legend, on a layer of their own above the plot: a hover changes
    /// only the plate's text, and repainting the whole plot for it cost as much as a zoom step
    /// with the whole piece on screen (issue #9). They never move, so this changes nothing on
    /// screen.
    private let plateLayer = CALayer()
    private let plateDelegate = PlateLayerDelegate()
    fileprivate final class PlateLayerDelegate: NSObject, CALayerDelegate {
        weak var view: TimelineView?
        func draw(_ layer: CALayer, in ctx: CGContext) {
            guard let view else { return }
            var r = view.renderer
            r.textMatrixFlipped = true
            r.style = view.style
            r.options = view.options
            r.flipped = true
            view.drawPlates(in: ctx, renderer: r)
        }
        func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
    }

    private func redrawPlates() {
        guard bounds.width > 1 else { return }
        withoutImplicitAnimations { plateLayer.setNeedsDisplay() }
    }

    /// Paints everything the CoreGraphics pass owns into `ctx`. `flipped` is false for a plain
    /// bitmap context (the snapshot and the tests), true for a view's context.
    /// `plates: false` leaves out the hover plate and legend, which the view draws on a layer of
    /// their own; an offscreen render keeps the default.
    public func drawContents(in ctx: CGContext, flipped: Bool = true, textMatrixFlipped: Bool = true, plates: Bool = true) {
        var r = renderer
        r.textMatrixFlipped = textMatrixFlipped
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
               region: shownRegion.map { min($0.0, $0.1)...max($0.0, $0.1) }, playing: playingTrajectories)
        // The handles, the rubber band and the tooltip are drawn in view coordinates, so in an
        // unflipped context they need the same flip the renderer applies to itself.
        if !pendingPoints.isEmpty {
            r.drawPendingPolyline(in: ctx, rect: bounds, viewport: viewport, points: pendingPoints)
        }
        ctx.saveGState()
        if !flipped {
            ctx.translateBy(x: 0, y: bounds.maxY + bounds.minY)
            ctx.scaleBy(x: 1, y: -1)
        }
        if onAnchoredStroke != nil {
            ctx.setLineWidth(1.5)
            for a in strokeAnchors where viewport.containsTime(a.t) {
                let q = CGPoint(x: viewport.x(forTime: a.t, in: bounds), y: viewport.y(forLogFreq: a.lf, in: bounds))
                let dot = CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.fillEllipse(in: dot)
                ctx.setStrokeColor(style.previewColor)
                ctx.strokeEllipse(in: dot)
            }
        }
        if let shown = shownRegion, onRegionChange != nil {
            r.drawRegionGrips(in: ctx, rect: bounds, viewport: viewport,
                              region: min(shown.0, shown.1)...max(shown.0, shown.1))
        }
        if let ghost = regionEdgeGhost {
            r.drawRegionEdgeGhost(in: ctx, rect: bounds, viewport: viewport, time: ghost)
        }
        if let ghost = regionBodyGhost {
            r.drawRegionGhostOutline(in: ctx, rect: bounds, viewport: viewport,
                                     region: min(ghost.0, ghost.1)...max(ghost.0, ghost.1))
        }
        drawHandles(in: ctx)
        drawSelectionRect(in: ctx)
        ctx.restoreGState()
        if plates { drawPlates(in: ctx, renderer: r) }
    }

    private func drawHandles(in ctx: CGContext) {
        guard !dragHandles.isEmpty else { return }
        ctx.saveGState()
        for h in dragHandles {
            guard viewport.containsTime(h.time) else { continue }
            let p = CGPoint(x: viewport.x(forTime: h.time, in: bounds), y: viewport.y(forLogFreq: h.logFreq, in: bounds))
            let rect = CGRect(x: p.x - handleRadius, y: p.y - handleRadius, width: handleRadius * 2, height: handleRadius * 2)
            if h.isOrientation {
                // A hollow diamond, a little larger than a dot, so it reads as a different handle.
                let r = handleRadius + 1.5
                let d = CGMutablePath()
                d.move(to: CGPoint(x: p.x, y: p.y - r)); d.addLine(to: CGPoint(x: p.x + r, y: p.y))
                d.addLine(to: CGPoint(x: p.x, y: p.y + r)); d.addLine(to: CGPoint(x: p.x - r, y: p.y)); d.closeSubpath()
                ctx.addPath(d); ctx.setFillColor(style.background); ctx.fillPath()
                ctx.addPath(d); ctx.setStrokeColor(style.playheadColor); ctx.setLineWidth(2); ctx.strokePath()
                continue
            }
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

    fileprivate func drawPlates(in ctx: CGContext, renderer r: TimelineRenderer) {
        if let text = tooltipText, !text.isEmpty {
            r.drawTooltip(text, in: ctx, rect: plateRect(for: text, corner: tooltipCorner, renderer: r))
        }
        if let text = legendText, !text.isEmpty {
            let corner = legendCorner ?? tooltipCorner.opposite
            r.drawTooltip(text, in: ctx, rect: plateRect(for: text, corner: corner, renderer: r))
        }
    }

    /// Where a plate sits: pinned to its corner, growing inward. Public so a caller can put the
    /// same plate in an offscreen render.
    public func plateRect(for text: String, corner: TooltipCorner, renderer r: TimelineRenderer) -> CGRect {
        let size = r.tooltipSize(text)
        let m = tooltipMargin
        let origin: CGPoint
        switch corner {
        case .topLeading: origin = CGPoint(x: bounds.minX + m, y: bounds.minY + m)
        case .topTrailing: origin = CGPoint(x: bounds.maxX - m - size.width, y: bounds.minY + m)
        case .bottomLeading: origin = CGPoint(x: bounds.minX + m, y: bounds.maxY - m - size.height)
        case .bottomTrailing: origin = CGPoint(x: bounds.maxX - m - size.width, y: bounds.maxY - m - size.height)
        }
        return CGRect(origin: origin, size: size)
    }

    /// Repaints the CoreGraphics content without touching the spectrogram or the playhead —
    /// what a hover or a drag needs.
    public func redrawContentsPublic() {
        guard bounds.width > 1 else { return }
        // Painted when the frame commits, together with anything else that changed.
        withoutImplicitAnimations { contentLayer.setNeedsDisplay() }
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
            !traj.isSilent && !options.hiddenTracks.contains(traj.track) && !options.isFaded(track: traj.track) &&
            traj.points.contains { $0.t >= t0 && $0.t <= t1 && $0.lf >= lfLo && $0.lf <= lfHi }
        }.map(\.id)
    }

    /// The handle under a view point: the NEAREST one within `effectiveHandleHitRadius`.
    /// Nearest matters on a touch screen, where a 22 pt radius makes neighbouring dots overlap
    /// and "first in the array" would grab the wrong one.
    public func handle(at point: CGPoint) -> DragHandle? {
        let r = effectiveHandleHitRadius
        var best: (DragHandle, CGFloat)?
        for h in dragHandles {
            let p = CGPoint(x: viewport.x(forTime: h.time, in: bounds),
                            y: viewport.y(forLogFreq: h.logFreq, in: bounds))
            let d = hypot(p.x - point.x, p.y - point.y)
            if d <= r, best == nil || d < best!.1 { best = (h, d) }
        }
        return best?.0
    }

    /// The region edge under a view point, if a region is showing and the press is within
    /// `effectiveRegionEdgeGrab` of one. The nearer edge wins when they are close together.
    public func regionEdge(at point: CGPoint) -> RegionEdge? {
        guard let region, onRegionChange != nil else { return nil }
        let grab = effectiveRegionEdgeGrab
        let lowerX = viewport.x(forTime: min(region.0, region.1), in: bounds)
        let upperX = viewport.x(forTime: max(region.0, region.1), in: bounds)
        let dLower = abs(point.x - lowerX), dUpper = abs(point.x - upperX)
        guard min(dLower, dUpper) <= grab else { return nil }
        return dLower <= dUpper ? .lower : .upper
    }

    // MARK: - Playhead

    private func rebuildPlayhead() {
        defer { disableImplicitActionsEverywhere() }
        withoutImplicitAnimations {
            blockPlayheadLayer.backgroundColor = style.playheadColor.idtapWithAlpha(style.playheadAlpha)
            blockPlayheadLayer.isHidden = playheadStyle != .block
            // 2 pt of the playhead colour with a 1 pt white edge each side: legible on the light
            // plot and on a dark spectrogram alike.
            playheadLineLayer.backgroundColor = style.playheadColor
            playheadLineLayer.borderColor = CGColor(gray: 1, alpha: 0.85)
            playheadLineLayer.borderWidth = 1
            for dot in dotLayers { dot.removeFromSuperlayer() }
            dotLayers.removeAll()
            lastDotTime = -.infinity
            lastBlockSecond = .nan
        }
        updatePlayhead()
    }

    /// The block playhead moves once per second, to `floor(time)`; the dotted playhead adds a
    /// line every `dotInterval` and fades it out. Nothing here interpolates a position.
    private func updatePlayhead(follow: Bool = false) {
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
        // The paused line jumps to each new time; it never travels.
        let lineVisible = showsPausedPlayheadLine && playheadStyle != .none && viewport.containsTime(playheadTime)
        withoutImplicitAnimations {
            playheadLineLayer.isHidden = !lineVisible
            if lineVisible {
                let x = viewport.x(forTime: playheadTime, in: bounds)
                playheadLineLayer.frame = CGRect(x: (x - 2).rounded(), y: bounds.minY, width: 4, height: bounds.height)
            }
        }
        if follow { followPlayheadIfNeeded() }
    }

    /// Whether the paused playhead line is showing, and where (for tests).
    var playheadLineFrame: CGRect? { playheadLineLayer.isHidden ? nil : playheadLineLayer.frame }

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

    /// True on iPadOS: everything the finger has to find is sized from the 44 pt target instead
    /// of from what looks right under a mouse.
    public var usesTouchTargets: Bool {
        #if canImport(UIKit)
        return true
        #else
        return false
        #endif
    }

    public var effectiveHandleHitRadius: CGFloat {
        idtapHandleHitRadius(handleRadius: handleRadius, touchRadius: touchHandleRadius,
                             isTouch: usesTouchTargets)
    }

    public var effectiveTrajectoryHitWidth: CGFloat {
        idtapTrajectoryHitWidth(pointerWidth: style.hitWidth, touchWidth: touchHitWidth,
                                isTouch: usesTouchTargets)
    }

    public var effectiveRegionEdgeGrab: CGFloat {
        idtapRegionEdgeGrab(pointerWidth: regionEdgeGrabWidth, touchWidth: touchRegionEdgeGrabWidth,
                            isTouch: usesTouchTargets)
    }

    public func trajectory(at point: CGPoint) -> DisplayTrajectory? {
        guard let cache else { return nil }
        var tester = TimelineHitTester(hitWidth: effectiveTrajectoryHitWidth)
        tester.hiddenTracks = options.hiddenTracks
        tester.activeTrack = options.activeTrack
        return tester.trajectory(at: point, in: bounds, viewport: viewport, cache: cache)
    }

    public func marker(at point: CGPoint) -> DisplayMarker? {
        guard let cache else { return nil }
        var tester = TimelineHitTester(hitWidth: effectiveTrajectoryHitWidth,
                                       markerRadius: usesTouchTargets ? touchHandleRadius : 8)
        tester.hiddenTracks = options.hiddenTracks
        tester.activeTrack = options.activeTrack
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

    /// Starts dragging one edge of the existing region. The region itself does not move until
    /// release; a dashed ghost line shows where the edge would land.
    public func beginRegionEdgeDrag(_ edge: RegionEdge, at point: CGPoint) {
        draggingRegionEdge = edge
        regionEdgeGhost = viewport.time(forX: point.x, in: bounds)
        redrawContentsPublic()
    }

    public func updateRegionEdgeDrag(to point: CGPoint) {
        guard draggingRegionEdge != nil else { return }
        regionEdgeGhost = viewport.time(forX: point.x, in: bounds)
        redrawContentsPublic()
    }

    /// Applies the edge move on release. Dragging one edge past the other swaps them rather
    /// than collapsing the region; a release closer than 3 pt to where it started is a no-op.
    public func endRegionEdgeDrag(at point: CGPoint, cancelled: Bool = false) {
        guard let edge = draggingRegionEdge, let current = region else { return }
        draggingRegionEdge = nil
        regionEdgeGhost = nil
        defer { setNeedsRedraw() }
        guard !cancelled else { return }
        let lower = min(current.0, current.1), upper = max(current.0, current.1)
        let t = viewport.time(forX: point.x, in: bounds)
        let moved = edge == .lower ? (t, upper) : (lower, t)
        let normalised = (min(moved.0, moved.1), max(moved.0, moved.1))
        guard abs(normalised.0 - lower) > 1e-9 || abs(normalised.1 - upper) > 1e-9 else { return }
        region = normalised
        onRegionChange?(normalised)
    }

    /// True when `point` is inside the region but not on either edge — the grab that moves the
    /// whole region.
    public func isInsideRegionBody(_ point: CGPoint) -> Bool {
        guard let region, onRegionChange != nil, regionEdge(at: point) == nil else { return false }
        let t = viewport.time(forX: point.x, in: bounds)
        return t > min(region.0, region.1) && t < max(region.0, region.1)
    }

    /// Drags the region as a whole. Ghost-until-release, like the edges: the committed region
    /// stays where it is and a dashed outline shows where it would land.
    public func beginRegionBodyDrag(at point: CGPoint) {
        guard let region else { return }
        draggingRegionBody = true
        regionBodyGrabOffset = viewport.time(forX: point.x, in: bounds) - min(region.0, region.1)
        regionBodyGhost = (min(region.0, region.1), max(region.0, region.1))
        redrawContentsPublic()
    }

    public func updateRegionBodyDrag(to point: CGPoint) {
        guard draggingRegionBody, let region else { return }
        regionBodyGhost = movedRegion(region, to: point)
        redrawContentsPublic()
    }

    /// Applies the move on release. The region keeps its length and is clamped inside
    /// [0, duration]; a release where it started is a no-op.
    public func endRegionBodyDrag(at point: CGPoint, cancelled: Bool = false) {
        guard draggingRegionBody, let current = region else { return }
        draggingRegionBody = false
        regionBodyGhost = nil
        defer { setNeedsRedraw() }
        guard !cancelled else { return }
        let moved = movedRegion(current, to: point)
        guard abs(moved.0 - min(current.0, current.1)) > 1e-9 else { return }
        region = moved
        onRegionChange?(moved)
    }

    private func movedRegion(_ current: (Double, Double), to point: CGPoint) -> (Double, Double) {
        let lower = min(current.0, current.1), upper = max(current.0, current.1)
        let length = upper - lower
        var start = viewport.time(forX: point.x, in: bounds) - regionBodyGrabOffset
        let limit = max(limits.duration, upper)
        start = min(max(start, 0), max(limit - length, 0))
        return (start, start + length)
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
        setNeedsRedraw()
    }

    /// Hit-test a point and fire the matching callback, as a click would.
    public func performClick(at point: CGPoint) { handleClick(at: point) }

    /// Ramer–Douglas–Peucker: the points that keep the polyline within `tolerance`.
    static func simplify(_ pts: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        let a = pts[0], b = pts[pts.count - 1]
        let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 1e-9)
        var worst = 0, dmax: CGFloat = 0
        for i in 1..<(pts.count - 1) {
            let d = abs(dy * pts[i].x - dx * pts[i].y + b.x * a.y - b.y * a.x) / len
            if d > dmax { dmax = d; worst = i }
        }
        guard dmax > tolerance else { return [a, b] }
        let left = simplify(Array(pts[...worst]), tolerance: tolerance)
        let right = simplify(Array(pts[worst...]), tolerance: tolerance)
        return left.dropLast() + right
    }

    /// The stroke as key points left to right: a part drawn backwards in time is skipped.
    func freehandKeyPoints(_ stroke: [CGPoint]) -> [(time: Double, logFreq: Double)] {
        var forward: [CGPoint] = []
        for p in stroke where forward.last.map({ p.x > $0.x }) ?? true { forward.append(p) }
        return Self.simplify(forward, tolerance: freehandTolerance).map { p in
            (viewport.time(forX: p.x, in: bounds), viewport.logFreq(forY: p.y, in: bounds))
        }
    }

    private func updateFreehandLayer() {
        withoutImplicitAnimations {
            let path = CGMutablePath()
            if let f = freehandPoints.first { path.move(to: f); for p in freehandPoints.dropFirst() { path.addLine(to: p) } }
            freehandLayer.frame = overlayLayer.bounds
            freehandLayer.path = path
            freehandLayer.strokeColor = style.previewColor
            freehandLayer.isHidden = freehandPoints.count < 2
        }
    }

    /// The syllable under a point: its diamond on the curve, or its box in the line along the
    /// bottom. Syllables are their own things to click, ahead of the trajectory they start on.
    public func syllableMarker(at point: CGPoint) -> DisplayMarker? {
        guard options.syllables, let cache else { return nil }
        var tester = TimelineHitTester(hitWidth: effectiveTrajectoryHitWidth,
                                       markerRadius: usesTouchTargets ? touchHandleRadius : 8)
        tester.hiddenTracks = options.hiddenTracks
        tester.activeTrack = options.activeTrack
        return tester.syllable(at: point, in: bounds, viewport: viewport, cache: cache,
                               laneHeight: options.syllableLane ? style.phonemeFontSize + 12 : 0)
    }

    private func handleClick(at point: CGPoint) {
        if !placesTimes, let syllable = syllableMarker(at: point) { onMarkerClick?(syllable); return }
        if placesTimes {
            if let marker = marker(at: point) { onMarkerClick?(marker); return }
        } else if let traj = trajectory(at: point) { onTrajectoryClick?(traj); return }
        if let marker = marker(at: point) { onMarkerClick?(marker); return }
        let c = coordinates(at: point)
        onBackgroundClick?(c.time, c.logFreq)
    }

    /// Accumulates a scroll delta and takes one quantised step when it crosses the threshold.
    /// Exposed so the tests (and the SwiftUI wrapper) can drive it without synthesising events.
    public func accumulateScroll(dx: CGFloat, dy: CGFloat) {
        scrollAccumulator += dx
        verticalScrollAccumulator += dy
        // However many steps one event crosses, the view is set once, so a fast swipe costs
        // one redraw per event rather than one per step.
        var v = viewport
        while abs(scrollAccumulator) >= wheelStepThreshold {
            let sign: Double = scrollAccumulator > 0 ? 1 : -1
            scrollAccumulator -= CGFloat(sign) * wheelStepThreshold
            v = v.scrolled(byFraction: sign * wheelStepFraction, limits: limits)
        }
        while abs(verticalScrollAccumulator) >= wheelStepThreshold {
            let sign: Double = verticalScrollAccumulator > 0 ? 1 : -1
            verticalScrollAccumulator -= CGFloat(sign) * wheelStepThreshold
            v = v.scrolledVertically(byFraction: sign * wheelStepFraction, limits: limits)
        }
        setViewport(v)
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

    /// A trackpad pinch of this magnification (positive: fingers spreading). Spreading zooms
    /// in, pinching together zooms out; the other way round when `reverseWheelDirection` is set.
    public func pinch(_ magnification: CGFloat, around point: CGPoint?) {
        let r: CGFloat = reverseWheelDirection ? -1 : 1
        accumulateMagnification(magnification * r, around: point)
    }

    #if canImport(AppKit)
    /// How far a trackpad swipe moves the view (dx: later in time, dy: higher in pitch) so the
    /// picture follows the fingers: swipe right and the view goes back in time, swipe up and it
    /// goes down in pitch. `isDirectionInvertedFromDevice` undoes the Mac's natural-scrolling
    /// setting first, so the fingers decide, not the setting.
    public static func trackpadCameraMove(_ event: NSEvent, reversed: Bool) -> (dx: CGFloat, dy: CGFloat) {
        trackpadCameraMove(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                           invertedFromDevice: event.isDirectionInvertedFromDevice, reversed: reversed)
    }
    #endif

    /// The arithmetic of `trackpadCameraMove(_:reversed:)`, on raw deltas.
    public static func trackpadCameraMove(deltaX: CGFloat, deltaY: CGFloat, invertedFromDevice inverted: Bool,
                                          reversed: Bool) -> (dx: CGFloat, dy: CGFloat) {
        let fingersRight = inverted ? deltaX : -deltaX
        let fingersUp = inverted ? -deltaY : deltaY
        let r: CGFloat = reversed ? -1 : 1
        return (-fingersRight * r, -fingersUp * r)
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
        guard wheelScrollingEnabled else { return }
        if event.momentumPhase != [] { return }
        if !event.hasPreciseScrollingDeltas {
            // A mouse wheel reports lines, far below the trackpad threshold: one notch is one step.
            // The wheel moves through time; Shift + wheel (which macOS sends as a sideways delta)
            // moves in pitch.
            let r: CGFloat = reverseWheelDirection ? -1 : 1
            let time = event.scrollingDeltaY * r, pitch = -event.scrollingDeltaX * r
            if time != 0 { setViewport(viewport.scrolled(byFraction: (time > 0 ? 1 : -1) * mouseWheelNotchFraction, limits: limits)) }
            if pitch != 0 { setViewport(viewport.scrolledVertically(byFraction: (pitch > 0 ? 1 : -1) * mouseWheelNotchFraction, limits: limits)) }
            return
        }
        let (dx, dy) = Self.trackpadCameraMove(event, reversed: reverseWheelDirection)
        accumulateScroll(dx: dx, dy: dy)
        if event.phase == .ended || event.phase == .cancelled { resetGestureAccumulators() }
    }

    public override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pinch(event.magnification, around: point)
        if event.phase == .ended || event.phase == .cancelled { resetGestureAccumulators() }
    }

    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let a = strokeAnchor(at: p) {
            freehandAnchor = a
            freehandPoints = [CGPoint(x: viewport.x(forTime: a.t, in: bounds), y: viewport.y(forLogFreq: a.lf, in: bounds))]
            return
        }
        if let h = handle(at: p) {
            draggingHandle = h
            dragStart = p
            dragGhost = p
            return
        }
        if event.clickCount == 2, let cb = onTrajectoryDoubleClick, let traj = trajectory(at: p) {
            let c = coordinates(at: p)
            cb(traj, c.time, c.logFreq)
            return
        }
        if freehandDraws, onFreehandStroke != nil {
            freehandPoints = [p]
            return
        }
        if let edge = regionEdge(at: p), !event.modifierFlags.contains(.shift) {
            beginRegionEdgeDrag(edge, at: p)
            return
        }
        if !event.modifierFlags.contains(.shift), isInsideRegionBody(p), trajectory(at: p) == nil {
            beginRegionBodyDrag(at: p)
            return
        }
        if event.modifierFlags.contains(.shift), trajectory(at: p) == nil, onSelectionRect != nil {
            selectionRectStart = p
            selectionRect = CGRect(origin: p, size: .zero)
            selectionRectIsPlainPress = false
            return
        }
        if plainDragSelects, !placesTimes, trajectory(at: p) == nil, marker(at: p) == nil, onSelectionRect != nil,
           !shouldStartRegionDrag(at: p, shiftHeld: false) {
            selectionRectStart = p
            selectionRect = nil
            selectionRectIsPlainPress = true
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
        if !freehandPoints.isEmpty {
            if let last = freehandPoints.last, hypot(p.x - last.x, p.y - last.y) >= 1 { freehandPoints.append(p); updateFreehandLayer() }
            return
        }
        if draggingRegionEdge != nil {
            updateRegionEdgeDrag(to: p)
            return
        }
        if draggingRegionBody {
            updateRegionBodyDrag(to: p)
            return
        }
        if regionDragStart != nil {
            updateRegionDrag(to: p)
            return
        }
        if let s0 = selectionRectStart {
            if selectionRectIsPlainPress {
                guard abs(s0.x - p.x) >= 3 || abs(s0.y - p.y) >= 3 else { return }
                selectionRectIsPlainPress = false
            }
            selectionRect = CGRect(x: min(s0.x, p.x), y: min(s0.y, p.y), width: abs(p.x - s0.x), height: abs(p.y - s0.y))
            redrawContentsPublic()
            return
        }
        guard let h = draggingHandle else { return }
        dragGhost = p
        if let s0 = dragStart, abs(s0.x - p.x) >= 3 || abs(s0.y - p.y) >= 3 {
            let c = coordinates(at: p)
            onHandleDragMove?(h, c.time, c.logFreq)
        }
        redrawContentsPublic()
    }

    public override func mouseUp(with event: NSEvent) {
        if let first = freehandPoints.first {
            let stroke = freehandPoints
            freehandPoints = []
            updateFreehandLayer()
            let far = stroke.contains { abs($0.x - first.x) >= 3 || abs($0.y - first.y) >= 3 }
            let anchor = freehandAnchor
            freehandAnchor = nil
            if let anchor {
                // A press that never moves is still an ordinary click there (a dot, a pick).
                if far { onAnchoredStroke?(anchor, freehandKeyPoints(stroke)) } else { handleClick(at: first) }
            } else if far { onFreehandStroke?(freehandKeyPoints(stroke)) } else { handleClick(at: first) }
            return
        }
        if draggingRegionEdge != nil {
            endRegionEdgeDrag(at: convert(event.locationInWindow, from: nil))
            updateEdgeCursor(at: convert(event.locationInWindow, from: nil))
            return
        }
        if draggingRegionBody {
            endRegionBodyDrag(at: convert(event.locationInWindow, from: nil))
            return
        }
        if regionDragStart != nil {
            endRegionDrag(at: convert(event.locationInWindow, from: nil))
            return
        }
        if let s0 = selectionRectStart {
            let r = selectionRect ?? .zero
            selectionRectStart = nil
            selectionRect = nil
            if selectionRectIsPlainPress {
                // Never became a drag: an ordinary click on the background.
                selectionRectIsPlainPress = false
                handleClick(at: s0)
                return
            }
            let ids = trajectoryIDs(in: r)
            onSelectionRect?(ids, event.modifierFlags.contains(.command))
            setNeedsRedraw()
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
        setNeedsRedraw()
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

    /// Moves the dashed time guide to `point` (hidden over a marker, or with nil).
    public func moveTimeGuide(to point: CGPoint?) {
        guard placesTimes, let point, bounds.contains(point), marker(at: point) == nil else {
            timeGuideLayer.isHidden = true
            return
        }
        var x = point.x
        if let timeGuideSnap {
            guard let t = timeGuideSnap(viewport.time(forX: point.x, in: bounds)), viewport.containsTime(t) else {
                timeGuideLayer.isHidden = true
                return
            }
            x = viewport.x(forTime: t, in: bounds)
        }
        withoutImplicitAnimations {
            let x = x.rounded() + 0.5
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: bounds.minY))
            path.addLine(to: CGPoint(x: x, y: bounds.maxY))
            timeGuideLayer.frame = overlayLayer.bounds
            timeGuideLayer.path = path
            timeGuideLayer.strokeColor = style.previewColor
            timeGuideLayer.isHidden = false
        }
    }
    public var timeGuideShown: Bool { !timeGuideLayer.isHidden }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        moveTimeGuide(to: nil)
        if draggingRegionEdge == nil { updateEdgeCursor(at: nil) }
    }

    /// The resize arrows where a press would grab a region edge (mouseDown's order: a dot or a
    /// freehand stroke comes first), and while one is being dragged.
    private var showingResizeCursor = false
    private func updateEdgeCursor(at p: CGPoint?) {
        let onEdge = draggingRegionEdge != nil || (p.map { p in
            regionEdge(at: p) != nil && handle(at: p) == nil && strokeAnchor(at: p) == nil
                && !(freehandDraws && onFreehandStroke != nil)
        } ?? false)
        if onEdge { NSCursor.resizeLeftRight.set() }
        else if showingResizeCursor { NSCursor.arrow.set() }
        showingResizeCursor = onEdge
    }

    public override func mouseMoved(with event: NSEvent) {
        moveTimeGuide(to: convert(event.locationInWindow, from: nil))
        updateEdgeCursor(at: convert(event.locationInWindow, from: nil))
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
        case 53 where onEscape != nil: onEscape?()                   // Escape
        default: super.keyDown(with: event)
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        if let onEscape { onEscape() } else { super.cancelOperation(sender) }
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
            } else if let edge = regionEdge(at: p) {
                beginRegionEdgeDrag(edge, at: p)
            } else if isInsideRegionBody(p) {
                beginRegionBodyDrag(at: p)
            } else if shouldStartRegionDrag(at: p, shiftHeld: false) {
                beginRegionDrag(at: p)
            }
        case .changed:
            if let h = draggingHandle {
                dragGhost = p
                let c = coordinates(at: p)
                onHandleDragMove?(h, c.time, c.logFreq)
                redrawContents()
                return
            }
            if draggingRegionEdge != nil {
                updateRegionEdgeDrag(to: p)
                return
            }
            if draggingRegionBody {
                updateRegionBodyDrag(to: p)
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
            if draggingRegionEdge != nil {
                endRegionEdgeDrag(at: p, cancelled: g.state != .ended)
                resetGestureAccumulators()
                lastPanTranslation = .zero
                return
            }
            if draggingRegionBody {
                endRegionBodyDrag(at: p, cancelled: g.state != .ended)
                resetGestureAccumulators()
                lastPanTranslation = .zero
                return
            }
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
                setNeedsRedraw()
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
            setNeedsRedraw()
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
        withoutImplicitAnimations { contentLayer.setNeedsDisplay(); contentLayer.displayIfNeeded() }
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
