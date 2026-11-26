// Colours, widths and fonts. Defaults are the web app's, so a screenshot of the Mac app and a
// screenshot of the browser can be compared side by side.

import CoreGraphics
import CoreText
import Foundation

public extension CGColor {
    /// "#204580" / "204580" / "#204580ff".
    static func idtapHex(_ hex: String, alpha: CGFloat = 1) -> CGColor {
        var s = Substring(hex)
        if s.hasPrefix("#") { s = s.dropFirst() }
        var value: UInt64 = 0
        Scanner(string: String(s)).scanHexInt64(&value)
        let hasAlpha = s.count == 8
        let r = CGFloat((value >> (hasAlpha ? 24 : 16)) & 0xff) / 255
        let g = CGFloat((value >> (hasAlpha ? 16 : 8)) & 0xff) / 255
        let b = CGFloat((value >> (hasAlpha ? 8 : 0)) & 0xff) / 255
        let a = hasAlpha ? CGFloat(value & 0xff) / 255 * alpha : alpha
        return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// The web app's `adjustColorForSecondString`: 70 % of each channel.
    func idtapDarkened(_ factor: CGFloat = 0.7) -> CGColor {
        guard let c = components, c.count >= 3 else { return self }
        let a = numberOfComponents >= 4 ? c[3] : 1
        return CGColor(srgbRed: floor(c[0] * 255 * factor) / 255,
                       green: floor(c[1] * 255 * factor) / 255,
                       blue: floor(c[2] * 255 * factor) / 255,
                       alpha: a)
    }

    func idtapWithAlpha(_ alpha: CGFloat) -> CGColor { copy(alpha: alpha) ?? self }
}

public struct CanvasStyle: Equatable, @unchecked Sendable {
    /// EditorComponent.vue: `['#204580', '#802030', '#532080', '#428020']`.
    public var trackColors: [CGColor]
    /// `['#4089ff', '#ff4060', '#a640ff', '#83ff40']`.
    public var selectedTrackColors: [CGColor]
    public var background: CGColor
    /// The pitch axis's own fill (the web's tan `axisColor`); nil uses `background`.
    public var pitchAxisBackground: CGColor?
    public var sargamLineColor: CGColor
    /// Sa and Pa are 2 px, everything else 1 px (refreshSargamLines).
    public var sargamLineWidth: CGFloat = 1
    public var emphasisedSargamLineWidth: CGFloat = 2
    /// renderMelodicCurve: 3 px main string, 2 px second string.
    public var trajectoryWidth: CGFloat = 3
    public var secondStringTrajectoryWidth: CGFloat = 2
    /// The invisible 10 px "trajShadow" the web app hit-tests against.
    public var hitWidth: CGFloat = 10
    public var silentTrajectoryAlpha: CGFloat = 0.35
    /// The opacity of the tracks you're not editing, when `TimelineOptions.activeTrack` is set.
    public var inactiveTrackAlpha: CGFloat = 0.3
    public var melographColor: CGColor
    public var melographWidth: CGFloat = 1.5
    public var phraseDivisionColor: CGColor
    public var sectionStartColor: CGColor
    /// Section starts are heavier than phrase divisions and carry a name.
    public var sectionStartWidth: CGFloat = 3
    /// Phrase and section divisions as a soft shaded band in the background's tones with a
    /// faint line, so they read as structure rather than as one more curve. False keeps the
    /// web's solid track-coloured rule.
    public var softPhraseDivisions = false
    public var sectionLabelFontSize: CGFloat = 11
    public var meterPulseColor: CGColor
    public var playheadColor: CGColor
    /// The loop region: a translucent wash with solid edges (the web app's region borders).
    public var regionColor: CGColor
    public var regionAlpha: CGFloat = 0.18
    public var regionEdgeWidth: CGFloat = 2
    /// The hover tooltip's plate.
    public var tooltipBackground: CGColor
    public var tooltipTextColor: CGColor
    public var tooltipFontSize: CGFloat = 11
    public var tooltipPadding: CGFloat = 6
    /// The draw-mode preview polyline (dashed, so it cannot be mistaken for a committed
    /// trajectory) and the ghost line a region edge leaves while it is being dragged.
    public var previewColor: CGColor
    /// Highlight Trajs: the trajectory under the playhead while playing (the playhead's orange).
    public var playingTrajectoryColor: CGColor = .idtapHex("#f08a24")
    /// How much wider a selected trajectory is drawn, so the selection stands out.
    public var selectedTrajectoryExtraWidth: CGFloat = 1.5
    public var previewWidth: CGFloat = 2
    public var previewDash: [CGFloat] = [5, 4]
    /// The block playhead is drawn at 50 % opacity (the web app's playhead rect).
    public var playheadAlpha: CGFloat = 0.5
    public var labelColor: CGColor
    public var labelFontSize: CGFloat = 11
    /// renderSargam and renderBol use 14 pt, renderVowel and renderEndingConsonant 15 pt.
    public var sargamLabelFontSize: CGFloat = 14
    public var phonemeFontSize: CGFloat = 15
    /// Phoneme labels are stroked as well as filled in the web app; nil means fill only.
    public var phonemeStrokeColor: CGColor?
    public var phonemeStrokeWidth: CGFloat = 0
    /// Krintin arrows are drawn in their own colour (black in the web app), not the track's.
    public var articulationColor: CGColor
    /// d3.symbol areas: renderPlucks uses 40 (symbolTriangle), renderChikari 80 (symbolX).
    public var pluckSymbolArea: CGFloat = 40
    public var chikariSymbolArea: CGFloat = 80
    public var axisColor: CGColor
    public var axisFontSize: CGFloat = 10
    public var markerSize: CGFloat = 5

    public init(trackColors: [CGColor] = CanvasStyle.defaultTrackColors,
                selectedTrackColors: [CGColor] = CanvasStyle.defaultSelectedTrackColors,
                background: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                sargamLineColor: CGColor = .idtapHex("#c8c8c8"),
                melographColor: CGColor = .idtapHex("#00a0a0", alpha: 0.8),
                phraseDivisionColor: CGColor = .idtapHex("#808080"),
                sectionStartColor: CGColor = .idtapHex("#303030"),
                meterPulseColor: CGColor = .idtapHex("#b06020"),
                playheadColor: CGColor = .idtapHex("#303030"),
                regionColor: CGColor = .idtapHex("#2060c0"),
                tooltipBackground: CGColor = .idtapHex("#ffffff", alpha: 0.92),
                tooltipTextColor: CGColor = .idtapHex("#101010"),
                previewColor: CGColor = .idtapHex("#c05000"),
                labelColor: CGColor = .idtapHex("#101010"),
                axisColor: CGColor = .idtapHex("#404040"),
                articulationColor: CGColor = .idtapHex("#000000")) {
        self.trackColors = trackColors
        self.selectedTrackColors = selectedTrackColors
        self.background = background
        self.sargamLineColor = sargamLineColor
        self.melographColor = melographColor
        self.phraseDivisionColor = phraseDivisionColor
        self.sectionStartColor = sectionStartColor
        self.meterPulseColor = meterPulseColor
        self.playheadColor = playheadColor
        self.regionColor = regionColor
        self.tooltipBackground = tooltipBackground
        self.tooltipTextColor = tooltipTextColor
        self.previewColor = previewColor
        self.labelColor = labelColor
        self.axisColor = axisColor
        self.articulationColor = articulationColor
    }

    public static let defaultTrackColors: [CGColor] =
        ["#204580", "#802030", "#532080", "#428020"].map { CGColor.idtapHex($0) }
    public static let defaultSelectedTrackColors: [CGColor] =
        ["#4089ff", "#ff4060", "#a640ff", "#83ff40"].map { CGColor.idtapHex($0) }

    public func color(track: Int, string: Int, selected: Bool) -> CGColor {
        let palette = selected ? selectedTrackColors : trackColors
        let base = palette.isEmpty ? CGColor.idtapHex("#204580") : palette[track % palette.count]
        return string >= 1 ? base.idtapDarkened() : base
    }

    public func width(string: Int) -> CGFloat {
        string >= 1 ? secondStringTrajectoryWidth : trajectoryWidth
    }

    /// A dark scheme for the timeline over a spectrogram.
    public static var dark: CanvasStyle {
        var s = CanvasStyle(background: CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1),
                            sargamLineColor: .idtapHex("#ffffff", alpha: 0.22),
                            phraseDivisionColor: .idtapHex("#ffffff", alpha: 0.45),
                            sectionStartColor: .idtapHex("#ffffff", alpha: 0.8),
                            meterPulseColor: .idtapHex("#ffc080", alpha: 0.7),
                            playheadColor: .idtapHex("#ffffff"),
                            regionColor: .idtapHex("#60a0ff"),
                            tooltipBackground: .idtapHex("#181820", alpha: 0.92),
                            tooltipTextColor: .idtapHex("#f0f0f0"),
                            previewColor: .idtapHex("#ffb060"),
                            labelColor: .idtapHex("#f0f0f0"),
                            axisColor: .idtapHex("#c0c0c0"),
                            articulationColor: .idtapHex("#ffffff"))
        s.trackColors = ["#6aa0ff", "#ff6a80", "#c88aff", "#9ee06a"].map { CGColor.idtapHex($0) }
        return s
    }
}

/// What the timeline draws. All on by default except phonemes, which the web app hides at low
/// zoom levels.
public struct DisplayOptions: Equatable, Sendable {
    public var spectrogram = true
    public var melograph = true
    public var sargamLines = true
    public var trajectories = true
    public var sargamLabels = true
    /// Sargam letters repeated inside the plot at the left edge. Off by default: PitchAxisView
    /// owns those labels, and drawing both gives every line two names.
    public var inlineSargamLineLabels = false
    public var phonemes = true
    /// Syllable starts of the syllable tier: a tick under the curve, with the syllable's text when it has any.
    public var syllables = true
    /// Where a syllable's text is written: under its bar on the curve, in the line along the bottom, or both.
    public var syllableTextOnCurve = true
    public var syllableLane = true
    public var meter = true
    public var phraseDivisions = true
    public var markers = true
    /// Per-note glyphs (plucks, dampens, krintins, chikaris). Off in the overview strip, where
    /// a whole piece of them would be noise.
    public var glyphMarkers = true
    /// Tracks that are hidden entirely (the web app's `track.displaying`).
    public var hiddenTracks: Set<Int> = []
    /// The track being edited. The other tracks are drawn faded and can't be clicked or
    /// dragged. Nil draws every track at full strength (a one-track piece, the overview strip).
    public var activeTrack: Int? = nil
    public init() {}

    /// A track that's drawn faded because another one is being edited.
    public func isFaded(track: Int) -> Bool {
        guard let activeTrack else { return false }
        return track != activeTrack
    }
}

public extension DisplayMarker {
    /// Markers whose `layer` is a track index (everything except meter pulses, where it is the
    /// meter layer).
    var belongsToTrack: Bool { kind != .meterPulse }
}

public extension DisplayMarker {
    /// A glyph follows its trajectory's selection when Core gave it one (`trajectoryID` is nil
    /// for markers that belong to no trajectory, such as meter pulses).
    func isSelected(in selection: Set<String>) -> Bool {
        guard let id = trajectoryID else { return false }
        return selection.contains(id)
    }
}

/// `(Double, Double)?` has no `==`; regions are compared with this.
public func idtapRegionsEqual(_ a: (Double, Double)?, _ b: (Double, Double)?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (x?, y?): return x.0 == y.0 && x.1 == y.1
    default: return false
    }
}

// MARK: - Touch targets

/// Apple's minimum comfortable touch target. Everything the finger has to find on the iPad is
/// sized from this rather than from what looks right with a mouse.
public let idtapMinimumTouchTarget: CGFloat = 44

/// The radius a drag handle is *hit* at: the drawn radius plus a little slack for a pointer,
/// at least half a touch target for a finger. Pure so both branches can be tested on the Mac.
public func idtapHandleHitRadius(handleRadius: CGFloat, touchRadius: CGFloat, isTouch: Bool) -> CGFloat {
    isTouch ? max(touchRadius, idtapMinimumTouchTarget / 2) : handleRadius + 3
}

/// The stroke width a trajectory is hit at (the web app's 10 pt trajShadow with a mouse, a
/// finger-sized band on the iPad).
public func idtapTrajectoryHitWidth(pointerWidth: CGFloat, touchWidth: CGFloat, isTouch: Bool) -> CGFloat {
    isTouch ? max(touchWidth, idtapMinimumTouchTarget / 2) : pointerWidth
}

/// How wide either edge of the loop region is grabbable.
public func idtapRegionEdgeGrab(pointerWidth: CGFloat, touchWidth: CGFloat, isTouch: Bool) -> CGFloat {
    isTouch ? max(touchWidth, idtapMinimumTouchTarget / 2) : pointerWidth
}

/// Thickness the app should give the axis views. The time axis is draggable (scrub, region,
/// region edges) so on a touch screen it needs a full target; the pitch axis is only read.
public func idtapRecommendedTimeAxisThickness(isTouch: Bool) -> CGFloat {
    isTouch ? idtapMinimumTouchTarget : 26
}

public func idtapRecommendedPitchAxisThickness(isTouch: Bool) -> CGFloat {
    isTouch ? 56 : 52
}
