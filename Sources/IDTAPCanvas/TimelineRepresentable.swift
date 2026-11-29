// SwiftUI wrappers. SwiftUI is chrome only (PLAN.md non-negotiable 2): it hands the view its
// data and gets viewport changes and clicks back, and never animates anything inside it.
//
// The viewport is a two-way binding: the view changes it on scroll/zoom/follow, the app changes
// it from a transport or a search result. `updateNSView` only pushes values that differ, so a
// SwiftUI re-render costs nothing when nothing changed.

#if canImport(SwiftUI)
import SwiftUI

/// Whether the view must take a new piece: the hash of everything it draws.
func idtapFingerprint(_ piece: DisplayPiece?) -> String? {
    guard let piece else { return nil }
    // Content, not shape: a moved dot changes only points (see DisplayPiece.contentHash).
    return "\(piece.contentHash)"
}

func idtapFingerprint(_ melograph: MelographData?) -> String? {
    guard let melograph else { return nil }
    let first = melograph.chunks.first?.first
    let last = melograph.chunks.last?.last
    return "\(melograph.chunks.count)|\(first?.t ?? -1)|\(first?.lf ?? -1)|\(last?.t ?? -1)|\(last?.lf ?? -1)"
}

public struct TimelineConfiguration {
    public var displayPiece: DisplayPiece?
    public var spectrogram: SpectrogramData?
    public var melograph: MelographData?
    public var playheadTime: Double
    public var playheadStyle: PlayheadStyle
    public var colormap: Colormap
    public var intensityPower: Double
    public var style: CanvasStyle
    public var options: DisplayOptions
    public var selection: Set<String>
    public var limits: ViewportLimits?
    public var followsPlayhead: Bool
    /// True while playback is paused: draw a line at the playhead's exact time.
    public var showsPausedPlayheadLine: Bool = false
    public var dragHandles: [DragHandle] = []
    public var selectedHandleIndex: Int? = nil
    /// The loop / speed region in musical time, drawn as a translucent band.
    public var region: (Double, Double)? = nil
    /// When true a plain drag on the background draws a region (shift-drag still selects).
    public var regionMode: Bool = false
    /// A short plate in a fixed corner; the app usually fills it from `onHover`.
    public var tooltipText: String? = nil
    /// A pinned plate in the opposite corner (a legend, the region's length…).
    public var legendText: String? = nil
    /// Draw-mode preview: a static dashed polyline through these points.
    public var pendingPoints: [SIMDPoint] = []
    /// Whether the scroll wheel / trackpad moves the view. Off by default: the web app's
    /// accommodation suppresses wheel scrolling; the axes, keys and overview strip navigate.
    public var wheelScrollingEnabled: Bool = false
    /// Flip wheel and trackpad scrolling (both axes) and pinch zoom.
    public var reverseWheelDirection: Bool = false
    /// Phrase and chikari modes: a dashed line follows the pointer to show where a click lands,
    /// and clicks on curves count as clicks on the background (see `TimelineView.placesTimes`).
    public var placesTimes: Bool = false
    /// A plain drag on the background rubber-bands the selection (see `TimelineView.plainDragSelects`).
    public var plainDragSelects: Bool = false
    /// A drag draws a freehand stroke (see `TimelineView.freehandDraws`).
    public var freehandDraws: Bool = false
    public var onFreehandStroke: (([(time: Double, logFreq: Double)]) -> Void)? = nil
    /// Draw: free trajectory ends a drag can pull the next trajectory from.
    public var strokeAnchors: [SIMDPoint] = []
    public var onAnchoredStroke: ((SIMDPoint, [(time: Double, logFreq: Double)]) -> Void)? = nil
    /// Escape with the canvas focused.
    public var onEscape: (() -> Void)? = nil
    /// A double-click on a trajectory's line: (trajectory, time, log2 frequency).
    public var onTrajectoryDoubleClick: ((DisplayTrajectory, Double, Double) -> Void)? = nil
    /// Highlight Trajs: ids of the trajectories being played, drawn in the playing colour.
    public var playingTrajectories: Set<String> = []
    /// Where a click at a time would really place its thing (a division snaps to a trajectory
    /// boundary); the guide line is drawn there. Nil result hides the guide.
    public var timeGuideSnap: ((Double) -> Double?)? = nil

    public init(displayPiece: DisplayPiece? = nil,
                spectrogram: SpectrogramData? = nil,
                melograph: MelographData? = nil,
                playheadTime: Double = 0,
                playheadStyle: PlayheadStyle = .block,
                colormap: Colormap = .viridis,
                intensityPower: Double = 1,
                style: CanvasStyle = CanvasStyle(),
                options: DisplayOptions = DisplayOptions(),
                selection: Set<String> = [],
                limits: ViewportLimits? = nil,
                followsPlayhead: Bool = false,
                dragHandles: [DragHandle] = [],
                selectedHandleIndex: Int? = nil,
                region: (Double, Double)? = nil,
                regionMode: Bool = false,
                tooltipText: String? = nil,
                legendText: String? = nil,
                pendingPoints: [SIMDPoint] = [],
                wheelScrollingEnabled: Bool = false) {
        self.displayPiece = displayPiece
        self.spectrogram = spectrogram
        self.melograph = melograph
        self.playheadTime = playheadTime
        self.playheadStyle = playheadStyle
        self.colormap = colormap
        self.intensityPower = intensityPower
        self.style = style
        self.options = options
        self.selection = selection
        self.limits = limits
        self.followsPlayhead = followsPlayhead
        self.dragHandles = dragHandles
        self.selectedHandleIndex = selectedHandleIndex
        self.region = region
        self.regionMode = regionMode
        self.tooltipText = tooltipText
        self.legendText = legendText
        self.pendingPoints = pendingPoints
        self.wheelScrollingEnabled = wheelScrollingEnabled
    }
}

public struct TimelineRepresentable {
    @Binding public var viewport: Viewport
    public var configuration: TimelineConfiguration
    public var onTrajectoryClick: ((DisplayTrajectory) -> Void)?
    public var onMarkerClick: ((DisplayMarker) -> Void)?
    public var onBackgroundClick: ((Double, Double) -> Void)?
    public var onHover: ((Double, Double, DisplayTrajectory?) -> Void)?
    public var onHandleDragEnd: ((DragHandle, Double, Double) -> Void)?
    public var onHandleDragMove: ((DragHandle, Double, Double) -> Void)?
    public var onHandleClick: ((DragHandle) -> Void)?
    public var onContextMenu: ((DisplayTrajectory?, DisplayMarker?, Double, Double) -> [ContextMenuItem])?
    public var onSelectionRect: (([String], Bool) -> Void)?
    /// Reported when a region drag ends; nil means the region was cleared.
    public var onRegionChange: (((Double, Double)?) -> Void)?

    public init(viewport: Binding<Viewport>,
                configuration: TimelineConfiguration,
                onTrajectoryClick: ((DisplayTrajectory) -> Void)? = nil,
                onMarkerClick: ((DisplayMarker) -> Void)? = nil,
                onBackgroundClick: ((Double, Double) -> Void)? = nil,
                onHover: ((Double, Double, DisplayTrajectory?) -> Void)? = nil,
                onHandleDragEnd: ((DragHandle, Double, Double) -> Void)? = nil,
                onHandleDragMove: ((DragHandle, Double, Double) -> Void)? = nil,
                onHandleClick: ((DragHandle) -> Void)? = nil,
                onContextMenu: ((DisplayTrajectory?, DisplayMarker?, Double, Double) -> [ContextMenuItem])? = nil,
                onSelectionRect: (([String], Bool) -> Void)? = nil,
                onRegionChange: (((Double, Double)?) -> Void)? = nil) {
        self._viewport = viewport
        self.configuration = configuration
        self.onTrajectoryClick = onTrajectoryClick
        self.onMarkerClick = onMarkerClick
        self.onBackgroundClick = onBackgroundClick
        self.onHover = onHover
        self.onHandleDragEnd = onHandleDragEnd
        self.onHandleDragMove = onHandleDragMove
        self.onHandleClick = onHandleClick
        self.onContextMenu = onContextMenu
        self.onSelectionRect = onSelectionRect
        self.onRegionChange = onRegionChange
    }

    fileprivate func makeView() -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 800, height: 400))
        view.viewport = viewport
        view.onViewportChange = { v in
            // The view is the source of truth while the user is driving it; write back without
            // animating the change through SwiftUI.
            if v != viewport { viewport = v }
        }
        view.onTrajectoryClick = onTrajectoryClick
        view.onMarkerClick = onMarkerClick
        view.onBackgroundClick = onBackgroundClick
        view.onHover = onHover
        view.onHandleDragEnd = onHandleDragEnd
        view.onHandleDragMove = onHandleDragMove
        view.onHandleClick = onHandleClick
        view.onContextMenu = onContextMenu
        view.onSelectionRect = onSelectionRect
        view.onRegionChange = onRegionChange
        view.onContextMenu = onContextMenu
        view.onSelectionRect = onSelectionRect
        view.onRegionChange = onRegionChange
        apply(to: view)
        return view
    }

    fileprivate func apply(to view: TimelineView) {
        let c = configuration
        if let limits = c.limits, limits != view.limits { view.limits = limits }
        // Cheap identity, not Equatable: comparing two 3000-trajectory pieces point by point
        // on every SwiftUI update would cost more than a frame.
        if idtapFingerprint(view.displayPiece) != idtapFingerprint(c.displayPiece) {
            view.displayPiece = c.displayPiece
        }
        if view.spectrogram?.cols != c.spectrogram?.cols
            || view.spectrogram?.rows != c.spectrogram?.rows
            || (view.spectrogram == nil) != (c.spectrogram == nil) {
            view.spectrogram = c.spectrogram
        }
        if idtapFingerprint(view.melograph) != idtapFingerprint(c.melograph) {
            view.melograph = c.melograph
        }
        if view.selection != c.selection { view.selection = c.selection }
        view.playingTrajectories = c.playingTrajectories
        if view.dragHandles != c.dragHandles { view.dragHandles = c.dragHandles }
        if view.selectedHandleIndex != c.selectedHandleIndex { view.selectedHandleIndex = c.selectedHandleIndex }
        if !idtapRegionsEqual(view.region, c.region) { view.region = c.region }
        if view.regionMode != c.regionMode { view.regionMode = c.regionMode }
        if view.tooltipText != c.tooltipText { view.tooltipText = c.tooltipText }
        if view.legendText != c.legendText { view.legendText = c.legendText }
        if view.pendingPoints != c.pendingPoints { view.pendingPoints = c.pendingPoints }
        if view.wheelScrollingEnabled != c.wheelScrollingEnabled { view.wheelScrollingEnabled = c.wheelScrollingEnabled }
        if view.reverseWheelDirection != c.reverseWheelDirection { view.reverseWheelDirection = c.reverseWheelDirection }
        if view.placesTimes != c.placesTimes { view.placesTimes = c.placesTimes }
        if view.plainDragSelects != c.plainDragSelects { view.plainDragSelects = c.plainDragSelects }
        if view.freehandDraws != c.freehandDraws { view.freehandDraws = c.freehandDraws }
        view.onFreehandStroke = c.onFreehandStroke
        if view.strokeAnchors != c.strokeAnchors { view.strokeAnchors = c.strokeAnchors }
        view.onAnchoredStroke = c.onAnchoredStroke
        view.onEscape = c.onEscape
        view.onTrajectoryDoubleClick = c.onTrajectoryDoubleClick
        view.timeGuideSnap = c.timeGuideSnap
        view.onHandleDragEnd = onHandleDragEnd
        view.onHandleDragMove = onHandleDragMove
        view.onHandleClick = onHandleClick
        view.onContextMenu = onContextMenu
        view.onSelectionRect = onSelectionRect
        view.onRegionChange = onRegionChange
        if view.options != c.options { view.options = c.options }
        if view.colormap != c.colormap { view.colormap = c.colormap }
        if view.intensityPower != c.intensityPower { view.intensityPower = c.intensityPower }
        if view.followsPlayhead != c.followsPlayhead { view.followsPlayhead = c.followsPlayhead }
        if view.showsPausedPlayheadLine != c.showsPausedPlayheadLine { view.showsPausedPlayheadLine = c.showsPausedPlayheadLine }
        // Setting the style redraws everything; the host builds a fresh (equal) value on every
        // update, so compare first or each scroll step draws twice.
        if view.style != c.style { view.style = c.style }
        if view.viewport != viewport { view.viewport = viewport }
        if view.playheadStyle != c.playheadStyle { view.playheadStyle = c.playheadStyle }
        if view.playheadTime != c.playheadTime { view.playheadTime = c.playheadTime }
    }
}

#if canImport(AppKit)
extension TimelineRepresentable: NSViewRepresentable {
    public func makeNSView(context: Context) -> TimelineView { makeView() }
    public func updateNSView(_ view: TimelineView, context: Context) {
        view.onViewportChange = { v in if v != viewport { viewport = v } }
        view.onTrajectoryClick = onTrajectoryClick
        view.onMarkerClick = onMarkerClick
        view.onBackgroundClick = onBackgroundClick
        view.onHover = onHover
        view.onHandleDragEnd = onHandleDragEnd
        view.onHandleDragMove = onHandleDragMove
        view.onHandleClick = onHandleClick
        view.onContextMenu = onContextMenu
        view.onSelectionRect = onSelectionRect
        view.onRegionChange = onRegionChange
        view.onContextMenu = onContextMenu
        view.onSelectionRect = onSelectionRect
        view.onRegionChange = onRegionChange
        apply(to: view)
    }
}
#elseif canImport(UIKit)
extension TimelineRepresentable: UIViewRepresentable {
    public func makeUIView(context: Context) -> TimelineView { makeView() }
    public func updateUIView(_ view: TimelineView, context: Context) {
        view.onViewportChange = { v in if v != viewport { viewport = v } }
        view.onTrajectoryClick = onTrajectoryClick
        view.onMarkerClick = onMarkerClick
        view.onBackgroundClick = onBackgroundClick
        view.onHover = onHover
        view.onHandleDragEnd = onHandleDragEnd
        view.onHandleDragMove = onHandleDragMove
        view.onHandleClick = onHandleClick
        view.onContextMenu = onContextMenu
        view.onSelectionRect = onSelectionRect
        view.onRegionChange = onRegionChange
        view.onContextMenu = onContextMenu
        view.onSelectionRect = onSelectionRect
        view.onRegionChange = onRegionChange
        apply(to: view)
    }
}
#endif

/// The time axis as a SwiftUI view; place it directly under a `TimelineRepresentable` with the
/// same viewport binding.
public struct TimeAxisRepresentable {
    public var viewport: Viewport
    public var style: CanvasStyle
    public var labels: [DisplayMarker]
    /// Added to the labels only (an excerpt's start in the recording): "real time" on the axis.
    public var timeOffset: Double
    public var region: (Double, Double)?
    /// The phrase row (see `TimeAxisView.phraseStarts`); nil hides it.
    public var phraseStarts: [Double]?
    public var phrasesEnd: Double
    public var phraseDivisionColor: CGColor?
    public var onScrub: ((Double) -> Void)?
    public var onRegionChange: (((Double, Double)?) -> Void)?
    /// The Mac look's dark, Logic-style ruler (see `TimeAxisView.macRuler`).
    public var macRuler: Bool
    public var rulerLight: Bool
    public var playheadTime: Double?
    public var regionActive: Bool
    public var onContextMenu: ((Double, Double) -> [ContextMenuItem])?
    public var onPhraseRowClick: ((Double) -> Void)?
    /// Meter mode's cycle and beat ticks (see `TimeAxisView.meterTicks`); nil shows seconds.
    public var meterTicks: [MeterRulerTick]?

    public init(viewport: Viewport, style: CanvasStyle = CanvasStyle(),
                labels: [DisplayMarker] = [], timeOffset: Double = 0,
                region: (Double, Double)? = nil,
                phraseStarts: [Double]? = nil, phrasesEnd: Double = 0, phraseDivisionColor: CGColor? = nil,
                macRuler: Bool = false, rulerLight: Bool = false, playheadTime: Double? = nil, regionActive: Bool = false,
                onScrub: ((Double) -> Void)? = nil,
                onRegionChange: (((Double, Double)?) -> Void)? = nil,
                onContextMenu: ((Double, Double) -> [ContextMenuItem])? = nil,
                onPhraseRowClick: ((Double) -> Void)? = nil,
                meterTicks: [MeterRulerTick]? = nil) {
        self.meterTicks = meterTicks
        self.onContextMenu = onContextMenu
        self.onPhraseRowClick = onPhraseRowClick
        self.macRuler = macRuler
        self.rulerLight = rulerLight
        self.playheadTime = playheadTime
        self.regionActive = regionActive
        self.viewport = viewport
        self.style = style
        self.labels = labels
        self.timeOffset = timeOffset
        self.region = region
        self.phraseStarts = phraseStarts
        self.phrasesEnd = phrasesEnd
        self.phraseDivisionColor = phraseDivisionColor
        self.onScrub = onScrub
        self.onRegionChange = onRegionChange
    }

    fileprivate func configure(_ v: TimeAxisView) {
        v.style = style
        v.labels = labels
        v.phraseStarts = phraseStarts
        v.phrasesEnd = phrasesEnd
        if let c = phraseDivisionColor { v.phraseDivisionColor = c }
        v.timeOffset = timeOffset
        v.meterTicks = meterTicks
        v.macRuler = macRuler
        v.rulerLight = rulerLight
        v.playheadTime = playheadTime
        v.regionActive = regionActive
        v.onScrub = onScrub
        v.onContextMenu = onContextMenu
        v.onPhraseRowClick = onPhraseRowClick
        v.onRegionChange = onRegionChange
        if !idtapRegionsEqual(v.region, region) { v.region = region }
        v.viewport = viewport
    }
}

/// The pitch axis as a SwiftUI view; place it to the left of the timeline.
public struct PitchAxisRepresentable {
    public var viewport: Viewport
    public var style: CanvasStyle
    public var sargamLines: [SargamLine]
    /// Twelve note names from C: draw the axis as a piano keyboard (Western names).
    public var pianoKeyNames: [String]?

    public init(viewport: Viewport, style: CanvasStyle = CanvasStyle(), sargamLines: [SargamLine] = [], pianoKeyNames: [String]? = nil) {
        self.viewport = viewport
        self.style = style
        self.sargamLines = sargamLines
        self.pianoKeyNames = pianoKeyNames
    }

    fileprivate func configure(_ v: PitchAxisView) {
        v.style = style
        v.sargamLines = sargamLines
        v.pianoKeyNames = pianoKeyNames
        v.viewport = viewport
    }
}

/// The overview strip as a SwiftUI view: give it the piece, the current viewport, and a
/// handler that recentres the timeline.
public struct OverviewStripRepresentable {
    public var viewport: Viewport
    public var displayPiece: DisplayPiece?
    public var spectrogram: SpectrogramData?
    public var showsSpectrogram: Bool
    public var colormap: Colormap
    public var intensityPower: Double
    public var style: CanvasStyle
    public var options: DisplayOptions
    public var onCenterRequest: ((Double) -> Void)?

    public init(viewport: Viewport,
                displayPiece: DisplayPiece? = nil,
                spectrogram: SpectrogramData? = nil,
                showsSpectrogram: Bool = true,
                colormap: Colormap = .greys,
                intensityPower: Double = 1,
                style: CanvasStyle = CanvasStyle(),
                options: DisplayOptions = DisplayOptions(),
                onCenterRequest: ((Double) -> Void)? = nil) {
        self.viewport = viewport
        self.displayPiece = displayPiece
        self.spectrogram = spectrogram
        self.showsSpectrogram = showsSpectrogram
        self.colormap = colormap
        self.intensityPower = intensityPower
        self.style = style
        self.options = options
        self.onCenterRequest = onCenterRequest
    }

    fileprivate func configure(_ v: OverviewStripView) {
        // Same cheap identity as the timeline: the thumbnail is only rebuilt when the piece
        // really changed, never on every SwiftUI update.
        if idtapFingerprint(v.displayPiece) != idtapFingerprint(displayPiece) { v.displayPiece = displayPiece }
        if v.spectrogram?.cols != spectrogram?.cols || v.spectrogram?.rows != spectrogram?.rows
            || (v.spectrogram == nil) != (spectrogram == nil) {
            v.spectrogram = spectrogram
        }
        if v.showsSpectrogram != showsSpectrogram { v.showsSpectrogram = showsSpectrogram }
        if v.colormap != colormap { v.colormap = colormap }
        if v.intensityPower != intensityPower { v.intensityPower = intensityPower }
        if v.options != options { v.options = options }
        v.onCenterRequest = onCenterRequest
        v.viewport = viewport
    }
}

#if canImport(AppKit)
extension OverviewStripRepresentable: NSViewRepresentable {
    public func makeNSView(context: Context) -> OverviewStripView {
        let v = OverviewStripView(frame: CGRect(x: 0, y: 0, width: 800, height: 72))
        v.style = style
        configure(v)
        return v
    }
    public func updateNSView(_ v: OverviewStripView, context: Context) { configure(v) }
}
#elseif canImport(UIKit)
extension OverviewStripRepresentable: UIViewRepresentable {
    public func makeUIView(context: Context) -> OverviewStripView {
        let v = OverviewStripView(frame: CGRect(x: 0, y: 0, width: 800, height: 72))
        v.style = style
        configure(v)
        return v
    }
    public func updateUIView(_ v: OverviewStripView, context: Context) { configure(v) }
}
#endif

#if canImport(AppKit)
extension TimeAxisRepresentable: NSViewRepresentable {
    public func makeNSView(context: Context) -> TimeAxisView {
        let v = TimeAxisView(frame: CGRect(x: 0, y: 0, width: 800, height: 24)); configure(v); return v
    }
    public func updateNSView(_ v: TimeAxisView, context: Context) { configure(v) }
}
extension PitchAxisRepresentable: NSViewRepresentable {
    public func makeNSView(context: Context) -> PitchAxisView {
        let v = PitchAxisView(frame: CGRect(x: 0, y: 0, width: 48, height: 400)); configure(v); return v
    }
    public func updateNSView(_ v: PitchAxisView, context: Context) { configure(v) }
}
#elseif canImport(UIKit)
extension TimeAxisRepresentable: UIViewRepresentable {
    public func makeUIView(context: Context) -> TimeAxisView {
        let v = TimeAxisView(frame: CGRect(x: 0, y: 0, width: 800, height: 24)); configure(v); return v
    }
    public func updateUIView(_ v: TimeAxisView, context: Context) { configure(v) }
}
extension PitchAxisRepresentable: UIViewRepresentable {
    public func makeUIView(context: Context) -> PitchAxisView {
        let v = PitchAxisView(frame: CGRect(x: 0, y: 0, width: 48, height: 400)); configure(v); return v
    }
    public func updateUIView(_ v: PitchAxisView, context: Context) { configure(v) }
}
#endif
#endif
