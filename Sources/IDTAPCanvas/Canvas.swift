// IDTAPCanvas — STUB SURFACE. The IDTAPCanvas worker fills this in.
//
// Contract with the integrator (see docs/briefs/canvas.md):
//   • `Viewport` is the only coordinate authority: musical time on x, log2(Hz) on y.
//   • `DisplayPiece` is a pure-data description of what to draw; Core builds it from a Piece
//     at integration time. Canvas never imports Core.
//   • `TimelineView` (NSView on macOS, UIView on iOS) owns its viewport. It is NOT placed in a
//     scroll view. Scrolling is quantised. No CoreAnimation implicit animations. Ever.

import Foundation
import IDTAPScore

public struct Viewport: Equatable, Sendable {
    public var timeStart: Double
    public var timeEnd: Double
    public var logFreqMin: Double
    public var logFreqMax: Double
    public init(timeStart: Double, timeEnd: Double, logFreqMin: Double, logFreqMax: Double) {
        self.timeStart = timeStart; self.timeEnd = timeEnd
        self.logFreqMin = logFreqMin; self.logFreqMax = logFreqMax
    }
    public var timeSpan: Double { timeEnd - timeStart }
    public var logFreqSpan: Double { logFreqMax - logFreqMin }
}

/// A polyline in (seconds, log2 Hz), already sampled by Core from Trajectory.compute.
public struct DisplayTrajectory: Hashable, Sendable {
    public var id: String
    public var track: Int
    public var string: Int
    public var points: [SIMDPoint]
    public var trajectoryID: Int32
    public var isSilent: Bool
    public init(id: String, track: Int, string: Int, points: [SIMDPoint], trajectoryID: Int32, isSilent: Bool) {
        self.id = id; self.track = track; self.string = string; self.points = points
        self.trajectoryID = trajectoryID; self.isSilent = isSilent
    }
}

public struct SIMDPoint: Hashable, Sendable {
    public var t: Double
    public var lf: Double
    public init(t: Double, lf: Double) { self.t = t; self.lf = lf }
}

public struct SargamLine: Hashable, Sendable {
    public var logFreq: Double
    public var label: String
    /// 0 = sa, 1 = pa, 2 = other; drawn with decreasing emphasis.
    public var rank: Int
    public init(logFreq: Double, label: String, rank: Int) { self.logFreq = logFreq; self.label = label; self.rank = rank }
}

public struct DisplayMarker: Hashable, Sendable {
    public enum Kind: Sendable { case pluck, dampen, hammerOn, hammerOff, slide, krintin, chikari, phraseDivision, sectionStart, meterPulse, sargamLabel, vowel, consonant, bol, syllable }
    public var kind: Kind
    public var time: Double
    public var logFreq: Double?      // nil = spans full height (phrase divisions, meter)
    public var text: String?
    public var layer: Int            // meter layer or track index
    /// The string a glyph belongs to; second-string glyphs take the darkened colour.
    public var string: Int
    /// Label placement for sargam labels, as renderSargam chooses it: 0 below, 1 above,
    /// 2 above-left, 3 below-left, 4 above-right, 5 below-right. nil = renderer's default.
    public var position: Int?
    /// The trajectory this glyph belongs to, when it belongs to one (so selection can colour it).
    public var trajectoryID: String?
    /// Phrase the marker belongs to (phrase divisions, section starts, chikaris, labels); nil
    /// for meter pulses and track-level markers.
    public var phraseIdx: Int?
    public init(kind: Kind, time: Double, logFreq: Double? = nil, text: String? = nil, layer: Int = 0, string: Int = 0, position: Int? = nil, trajectoryID: String? = nil, phraseIdx: Int? = nil) {
        self.kind = kind; self.time = time; self.logFreq = logFreq; self.text = text; self.layer = layer; self.string = string; self.position = position; self.trajectoryID = trajectoryID; self.phraseIdx = phraseIdx
    }
}

public struct DisplayPiece: Equatable, Sendable {
    public var duration: Double { didSet { rehash() } }
    public var trajectories: [DisplayTrajectory] { didSet { rehash() } }
    public var sargamLines: [SargamLine] { didSet { rehash() } }
    public var markers: [DisplayMarker] { didSet { rehash() } }
    /// A hash of everything drawn (every point of every line, every marker), kept current. The
    /// view compares it to decide whether to take a new piece: a dot drag changes only points,
    /// so anything coarser (counts, ids) misses it and the old picture stays up.
    public private(set) var contentHash: Int = 0
    public init(duration: Double, trajectories: [DisplayTrajectory] = [], sargamLines: [SargamLine] = [], markers: [DisplayMarker] = []) {
        self.duration = duration; self.trajectories = trajectories; self.sargamLines = sargamLines; self.markers = markers
        rehash()
    }
    private mutating func rehash() {
        var h = Hasher()
        h.combine(duration); h.combine(trajectories); h.combine(sargamLines); h.combine(markers)
        contentHash = h.finalize()
    }
}

/// The server's constant-Q matrix: `rows` frequency bins (top row = highest frequency, as the
/// Python flips it) × `cols` time columns of uint8, spanning [logFreqMin, logFreqMax] and
/// [0, duration].
public struct SpectrogramData: Sendable {
    public var rows: Int
    public var cols: Int
    public var bytes: Data
    public var logFreqMin: Double   // log2(75)
    public var logFreqMax: Double   // log2(2400)
    public var duration: Double
    public init(rows: Int, cols: Int, bytes: Data, logFreqMin: Double, logFreqMax: Double, duration: Double) {
        self.rows = rows; self.cols = cols; self.bytes = bytes
        self.logFreqMin = logFreqMin; self.logFreqMax = logFreqMax; self.duration = duration
    }
}

/// Melograph: chunks of (time, Hz) with gaps between chunks.
public struct MelographData: Sendable, Equatable {
    public var chunks: [[SIMDPoint]]
    public init(chunks: [[SIMDPoint]]) { self.chunks = chunks }
}

public enum PlayheadStyle: Sendable { case block, dotted, none }

/// A draggable control point of the selected trajectory (the web's drag dot). The app
/// computes these from the model; the view draws them and reports a drag's release.
public struct DragHandle: Equatable, Sendable {
    public var trajectoryID: String
    public var index: Int
    public var time: Double
    public var logFreq: Double
    /// A shape's orientation dot (a sloped bend's slope), drawn as a hollow diamond rather
    /// than a filled dot.
    public var isOrientation: Bool
    public init(trajectoryID: String, index: Int, time: Double, logFreq: Double, isOrientation: Bool = false) {
        self.trajectoryID = trajectoryID; self.index = index; self.time = time; self.logFreq = logFreq
        self.isOrientation = isOrientation
    }
}


/// One entry of a context menu the app supplies for a right-click on the timeline.
public struct ContextMenuItem {
    public var title: String
    public var isEnabled: Bool
    public var isSeparator: Bool
    public var isChecked: Bool = false
    public var children: [ContextMenuItem]? = nil
    public var action: () -> Void
    public init(_ title: String, isEnabled: Bool = true, isChecked: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.isEnabled = isEnabled; self.isSeparator = false; self.isChecked = isChecked; self.action = action
    }
    public static func submenu(_ title: String, _ children: [ContextMenuItem]) -> ContextMenuItem {
        var i = ContextMenuItem(title, action: {}); i.children = children; return i
    }
    public static var separator: ContextMenuItem {
        var i = ContextMenuItem("-", action: {}); i.isSeparator = true; return i
    }
}
