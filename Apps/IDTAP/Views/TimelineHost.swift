import SwiftUI
import IDTAPCanvas
#if canImport(AppKit)
import AppKit
#endif

/// Hosts the canvas package's timeline with its two axes. Everything positional is quantised
/// inside `TimelineView`; this wrapper only forwards state.
struct TimelineHost: View {
    @Bindable var document: DocumentSession
    @AppStorage(TimelineNavigator.storageKey) private var navigator = TimelineNavigator.overview
    @AppStorage(WheelScrolling.storageKey) private var wheelScrolling = true
    @AppStorage(WheelScrolling.reverseKey) private var reverseScroll = false

    private var style: CanvasStyle { WebTheme.canvasStyle() }
    @State private var cardSize = CGSize(width: SelectionShapeCard.width, height: 160)

    /// The selected trajectory's box in the plot (view coordinates, y down): one sounding
    /// trajectory whose shape a pick would change (Select, or clicked in Draw), at least partly
    /// in view; nil otherwise.
    private func selectedTrajectoryRect(in bounds: CGRect) -> CGRect? {
        guard document.shapePickRetypes, document.isEditable, document.selection.count == 1, let id = document.selection.first,
              let t = document.piece?.display.trajectories.first(where: { $0.id == id }), !t.isSilent, !t.points.isEmpty else { return nil }
        let v = document.viewport
        let xs = t.points.map { v.x(forTime: $0.t, in: bounds) }, ys = t.points.map { v.y(forLogFreq: $0.lf, in: bounds) }
        let r = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        return r.intersects(bounds) ? r : nil
    }

    @ViewBuilder private var shapeCard: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size)
            if let r = selectedTrajectoryRect(in: bounds) {
                let o = SelectionShapeCard.origin(for: r, card: cardSize, in: bounds)
                SelectionShapeCard(document: document)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { cardSize = $0 }
                    .offset(x: o.x, y: o.y)
            }
        }
    }


    private var options: DisplayOptions {
        var o = DisplayOptions()
        o.spectrogram = document.showSpectrogram
        o.melograph = document.showMelograph
        o.sargamLines = document.showSargamLines
        o.sargamLabels = document.showLabels
        o.phonemes = document.showPhonemes
        o.syllables = document.showSyllables
        o.syllableTextOnCurve = document.syllableTextOnCurve
        o.syllableLane = document.syllableLane
        o.meter = document.showMeter
        o.hiddenTracks = document.hiddenTracks
        o.activeTrack = document.activeTrackForCanvas
        return o
    }

    private var limits: ViewportLimits? {
        guard let p = document.piece else { return nil }
        return ViewportLimits(duration: p.duration, logFreqMin: p.pitchLimits.lowerBound,
                              logFreqMax: p.pitchLimits.upperBound)
    }

    private var configuration: TimelineConfiguration {
        var c = TimelineConfiguration(
            displayPiece: document.piece?.display,
            spectrogram: document.spectrogram,
            melograph: document.melograph,
            playheadTime: document.playheadTime,
            playheadStyle: document.playheadStyle,
            colormap: Colormap(rawValue: document.colormap) ?? .viridis,
            intensityPower: document.intensity,
            style: style,
            options: options,
            selection: document.selection,
            limits: limits,
            followsPlayhead: document.followPlayhead,
            dragHandles: document.dragHandles,
            selectedHandleIndex: document.selectedDot,
            region: document.loopRegion,
            regionMode: false,   // the loop is set by dragging on the ruler
            tooltipText: document.tooltipText,
            legendText: nil,   // shown in the mode row instead, off the plot
            pendingPoints: document.pendingPoints.map { SIMDPoint(t: $0.time, lf: $0.logFreq) },
            wheelScrollingEnabled: wheelScrolling)
        c.showsPausedPlayheadLine = !document.isPlaying
        c.playingTrajectories = document.playingTrajectoryIDs
        c.reverseWheelDirection = reverseScroll
        // Select: a plain drag on empty space draws a box that selects what it touches.
        c.plainDragSelects = document.editMode == .select
        // Draw ▸ Curve: a drag draws a freehand stroke that becomes a trajectory on release.
        c.freehandDraws = document.isEditable && document.editMode == .draw && document.drawStyle == .curve
        c.onFreehandStroke = { [document] pts in document.commitCurve(pts) }
        // Draw: drag from a free end dot to draw the next trajectory from it.
        c.strokeAnchors = document.drawAnchors
        if !c.strokeAnchors.isEmpty { c.onAnchoredStroke = { [document] a, pts in document.commitStroke(from: a, pts) } }
        c.onEscape = { [document] in document.escapeKey() }
        // Select: a double-click on a line cuts it in two there and edits the new dot.
        if document.isEditable && document.editMode == .select {
            c.onTrajectoryDoubleClick = { [document] traj, t, _ in document.splitTrajectory(traj.id, at: t) }
        }
        c.placesTimes = document.isEditable && (document.editMode == .phraseDivisions || document.editMode == .chikaris)
        if document.editMode == .phraseDivisions { c.timeGuideSnap = { [document] t in document.phraseDivisionTime(at: t) } }
        return c
    }

    /// The zoom boxes at the ends of the ruler: the web's lightgrey, or dark beside the Mac ruler.
    private var cornerBox: Color { WebTheme.corner }
    private var cornerText: Color { WebTheme.cornerText }

    var body: some View {
        let _ = PerfBodies.hit("TimelineHost")
        let pianoKeys = document.pitchNotation.pianoKeyNames()
        let axisWidth: CGFloat = pianoKeys == nil ? 44 : 64
        // XAxis.vue stacks a phrase row under the ticks, doubling the axis.
        let phraseStarts = document.piece == nil ? nil : document.phraseStarts
        let axisHeight: CGFloat = WebTheme.axisThickness * (phraseStarts == nil ? 1 : 2)
        VStack(spacing: 0) {
            // Renderer.vue: the x axis is sticky at the TOP of the plot, the y axis on the left,
            // with the zoom boxes in the corner.
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Text("+").frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                        .onTapGesture { document.zoomVertical(by: 1.25) }
                    Text("−").frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                        .onTapGesture { document.zoomVertical(by: 1 / 1.25) }
                }
                .font(WebTheme.font(12)).foregroundStyle(cornerText)
                .frame(width: axisWidth, height: axisHeight).background(cornerBox)
                .tip("Pitch zoom: + shows fewer octaves, − more")
                TimeAxisRepresentable(viewport: document.viewport, style: style,
                                      labels: document.piece?.display.markers.filter { $0.kind == .phraseDivision } ?? [],
                                      timeOffset: document.showRealTime ? (document.piece?.excerpt?.start ?? 0) : 0,
                                      // The Mac ruler keeps a switched-off loop as a grey cycle bar.
                                      region: WebTheme.isMac && document.loopEnd > document.loopStart
                                          ? (document.loopStart, document.loopEnd) : document.loopRegion,
                                      phraseStarts: phraseStarts,
                                      phrasesEnd: document.piece?.duration ?? 0,
                                      phraseDivisionColor: style.trackColors[document.editingTrack % style.trackColors.count],
                                      macRuler: WebTheme.isMac,
                                      rulerLight: WebTheme.isLight,
                                      playheadTime: WebTheme.isMac ? document.playheadTime : nil,
                                      regionActive: document.loopEnabled,
                                      onScrub: { t in document.seek(to: t) },
                                      onRegionChange: { r in document.regionChanged(r) },
                                      onContextMenu: { t, tol in document.rulerMenu(time: t, tolerance: tol) },
                                      onPhraseRowClick: document.editMode == .phraseDivisions && document.isEditable
                                          ? { t in document.insertPhraseDivision(at: t) } : nil,
                                      // Meter mode counts cycles and beats instead of seconds.
                                      meterTicks: document.editMode == .meter && !document.meters.isEmpty ? document.meterRulerTicks : nil)
                    .frame(height: axisHeight)
                HStack(spacing: 0) {
                    Text("−").frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                        .onTapGesture { document.zoom(by: 1 / 1.5) }
                    Text("+").frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                        .onTapGesture { document.zoom(by: 1.5) }
                }
                .font(WebTheme.font(12)).foregroundStyle(cornerText)
                .frame(width: WebTheme.scrollBar, height: axisHeight).background(cornerBox)
                .tip("Time zoom: + shows fewer seconds, − more")
            }
            HStack(spacing: 0) {
                PitchAxisRepresentable(viewport: document.viewport, style: WebTheme.pitchAxisStyle(),
                                       sargamLines: document.piece?.display.sargamLines ?? [],
                                       pianoKeyNames: pianoKeys)
                    .frame(width: axisWidth)
                TimelineRepresentable(
                    viewport: $document.viewport,
                    configuration: configuration,
                    onTrajectoryClick: { traj in
                        #if canImport(AppKit)
                        let shift = NSEvent.modifierFlags.contains(.shift)
                        #else
                        let shift = false
                        #endif
                        document.selectTrajectory(traj.id, extend: shift)
                    },
                    onMarkerClick: { m in document.markerClick(m) },
                    onBackgroundClick: { time, lf in document.backgroundClick(time: time, logFreq: lf) },
                    onHover: { t, lf, traj in document.hover(time: t, logFreq: lf, trajectory: traj) },
                    onHandleDragEnd: { h, t, lf in document.endHandleDrag(h, time: t, logFreq: lf) },
                    onHandleDragMove: { h, t, lf in document.previewHandleDrag(h, time: t, logFreq: lf) },
                    onHandleClick: { h in document.clickHandle(h) },
                    onContextMenu: { t, m, time, lf in document.contextMenu(trajectory: t, marker: m, time: time, logFreq: lf) },
                    onSelectionRect: { ids, extend in
                        if extend { document.selection.formUnion(ids) } else { document.selection = Set(ids) }
                    },
                    onRegionChange: { r in document.regionChanged(r) })
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { document.timelinePixelWidth = $0 }
                    .areaTooltip("The transcription: pitch goes up, time goes across. What a click does depends on the mode above. Wheel: through time (Shift + wheel: pitch); pinch or ⌘= ⌘− zoom; Space plays.\nTime axis (top): click to move the playhead; the tan row names the phrases. Pitch axis (left): the raga's notes. The +/− corners zoom pitch (left) and time (right).")
                    // The shape card pops out beside the one selected trajectory (#12).
                    .overlay(alignment: .topLeading) { shapeCard }
                // The vertical scroll column: ▲ ▼ and a pitch scroll bar between them.
                PitchScrollBar(document: document)
                    .frame(width: WebTheme.scrollBar)
                    .areaTooltip("Move up and down in pitch: ▲ ▼, drag the thumb, or click above or below it.")
            }
            // The horizontal navigation row, chosen in Settings: the overview strip or a scroll
            // bar. Both jump rather than slide.
            switch navigator {
            case .overview:
                HStack(spacing: 0) {
                    Color(white: 0.5).frame(width: axisWidth)
                    OverviewStripRepresentable(
                        viewport: document.viewport,
                        displayPiece: document.piece?.display,
                        spectrogram: document.spectrogram,
                        showsSpectrogram: document.showSpectrogram,
                        colormap: Colormap(rawValue: document.colormap) ?? .viridis,
                        intensityPower: document.intensity,
                        style: style,
                        onCenterRequest: { t in document.centerViewport(on: t) })
                        .areaTooltip("The whole piece in miniature. Click to jump there, or drag the box and let go. The gear (top right) switches to a scroll bar.")
                    Color(white: 0.5).frame(width: WebTheme.scrollBar)
                }
                .frame(height: 44)
            case .scrollBar:
                HStack(spacing: 0) {
                    Color(white: 0.5).frame(width: axisWidth)
                    TimelineScrollBar(document: document)
                        .areaTooltip("Move through the piece: drag the thumb, click beside it to page, or use ◀ ▶. The gear (top right) switches back to the overview.")
                    Color(white: 0.5).frame(width: WebTheme.scrollBar)
                }
                .frame(height: TimelineScrollBar.height)
            }
        }
    }
}
