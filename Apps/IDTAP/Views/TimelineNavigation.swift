import SwiftUI

/// Mouse wheel / trackpad scrolling of the timeline and the scroll bars. On by default.
enum WheelScrolling {
    static let storageKey = "studio.swara.idtap.wheelScrolling"
    /// Off (default): trackpad swipes and pinches move the picture with the fingers. On: swipes,
    /// pinch and the mouse wheel all go the other way. (A new key: the old "reverseScroll" flipped
    /// the two trackpad axes inconsistently.)
    static let reverseKey = "studio.swara.idtap.reverseScrollAndZoom"
    static var reversed: Bool { UserDefaults.standard.bool(forKey: reverseKey) }
}

/// How the bar under the timeline moves the view through the piece. Chosen in Settings.
enum TimelineNavigator: String, CaseIterable, Identifiable {
    /// A miniature of the whole piece with a box for what is on screen. Click to jump there;
    /// drag the box (a dashed outline follows) and the view jumps when you let go.
    case overview
    /// A scroll bar. Dragging the thumb moves the view in small jumps, dragging either end of
    /// it zooms, clicking the track pages a whole view, the arrows step half a view.
    case scrollBar

    var id: String { rawValue }
    static let storageKey = "studio.swara.idtap.timelineNavigator"

    var title: String {
        switch self {
        case .overview: return "Overview strip"
        case .scrollBar: return "Scroll bar"
        }
    }

    var detail: String {
        switch self {
        case .overview: return "A miniature of the whole piece. Click to jump there, or drag the box and let go."
        case .scrollBar: return "Drag the thumb to scroll, drag either end of it to zoom, click the track to page, or use the arrows."
        }
    }
}

/// The settings, shown in the toolbar popover and in the Settings window (⌘,).
struct SettingsView: View {
    @AppStorage(TimelineNavigator.storageKey) private var navigator = TimelineNavigator.overview
    @AppStorage(WheelScrolling.storageKey) private var wheelScrolling = true
    @AppStorage(WheelScrolling.reverseKey) private var reverseScroll = false
    @AppStorage(BarAppearance.storageKey) private var barAppearance = BarAppearance.defaultValue
    @AppStorage(ChromeMode.storageKey) private var chromeMode = ChromeMode.defaultValue

    var body: some View {
        Form {
            Section {
                Picker("Look", selection: $barAppearance) {
                    ForEach(BarAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Mac: a look modelled on Logic Pro, with the transport and position display at the top. swara.studio: the web editor's look, with the player at the bottom. Also in the editor bar's View menu.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Mode", selection: $chromeMode) {
                    ForEach(ChromeMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(barAppearance != .mac)
            } footer: {
                Text(barAppearance == .mac
                     ? "Light or dark bars, ruler and panels around the plot. The plot itself stays light. Match System follows the Mac's Appearance setting."
                     : "Light and dark modes are for the Mac look; the swara.studio look keeps the web's dark chrome.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Timeline navigation", selection: $navigator) {
                    ForEach(TimelineNavigator.allCases) { n in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(n.title)
                            Text(n.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .tag(n)
                    }
                }
                .pickerStyle(.radioGroup)
                Toggle("Mouse wheel and trackpad scrolling", isOn: $wheelScrolling)
                Toggle("Reverse scroll and zoom direction", isOn: $reverseScroll)
            } footer: {
                Text("Either way the timeline jumps rather than slides. The wheel moves through time a quarter view per notch; Shift + wheel moves in pitch. On a trackpad the picture follows your fingers: swipe right to go back in time, swipe up to go down in pitch, pinch together to zoom out. Reverse flips all of them. A trackpad swipes sideways for time, up and down for pitch. [ and ] scroll half a view.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
    }
}

/// The gear at the top right of the window.
struct SettingsButton: View {
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: { Label("Settings", systemImage: "gearshape") }
            .tip("Settings (⌘,)")
            .popover(isPresented: $shown, arrowEdge: .bottom) { SettingsView() }
    }
}

/// A horizontal scroll bar for the timeline that keeps the motion rule: the view (and the
/// thumb, which is drawn from the view) only ever jumps. The arrows are SwiftUI buttons; the
/// track and thumb are an AppKit view, like the overview strip, so mouse handling is AppKit's
/// own (predictable, and the first click works in an inactive window).
struct TimelineScrollBar: View {
    @Bindable var document: DocumentSession

    static let height: CGFloat = 18
    private var height: CGFloat { Self.height }
    private let arrowWidth: CGFloat = 22

    /// The track's frame in window-content coordinates (top-left origin), for IDTAP_SCROLLBAR_TEST.
    @MainActor static var debugTrackFrame: CGRect = .zero

    var body: some View {
        let duration = max(document.piece?.duration ?? 0, 0.001)
        let span = min(document.viewport.timeSpan, duration)
        HStack(spacing: 0) {
            arrow("chevron.left", help: "Scroll left half a view ([)") { document.scrollView(byFraction: -0.5) }
            ScrollTrackRepresentable(
                total: duration, position: document.viewport.timeStart, span: span,
                describe: { s in "Showing \(clock(s))–\(clock(s + span)). Drag the thumb to scroll, drag its ends to zoom in time, or click beside it to page." },
                minSpan: document.timeSpanLimits.lowerBound,
                onSetPosition: { s in document.centerViewport(on: s + span / 2) },
                onPage: { direction in document.scrollView(byFraction: Double(direction)) },
                onWheelStep: { direction in document.scrollView(byFraction: Double(direction) * 0.25) },
                onSetRange: { start, newSpan in
                    var v = document.viewport
                    v.timeStart = max(0, start)
                    v.timeEnd = v.timeStart + newSpan
                    document.viewport = v
                })
                .frame(height: height)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { Self.debugTrackFrame = $0 }
            arrow("chevron.right", help: "Scroll right half a view (])") { document.scrollView(byFraction: 0.5) }
        }
        .frame(height: height)
        .background(WebTheme.scrollTrack)
    }

    private func arrow(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(WebTheme.scrollArrow)
                .frame(width: arrowWidth, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(help)
    }

    private func clock(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}

/// The pitch scroll bar in the column right of the plot: ▲ and ▼ step half a view, the thumb
/// shows which part of the piece's pitch range is on screen (top = high). Drag it to move in
/// small jumps, drag either end to zoom in pitch; click above or below it to page.
struct PitchScrollBar: View {
    @Bindable var document: DocumentSession

    /// The track's frame in window-content coordinates, for IDTAP_SCROLLBAR_TEST.
    @MainActor static var debugTrackFrame: CGRect = .zero

    var body: some View {
        let limits = document.piece?.pitchLimits ?? (document.viewport.logFreqMin...document.viewport.logFreqMax)
        let total = max(limits.upperBound - limits.lowerBound, 0.001)
        let span = min(document.viewport.logFreqSpan, total)
        // Distance of the view's top below the top of the range.
        let position = min(max(limits.upperBound - document.viewport.logFreqMax, 0), total - span)
        VStack(spacing: 0) {
            step("chevron.up", help: "Up in pitch, half a view") { setTop(position - span / 2, limits, span) }
            ScrollTrackRepresentable(
                vertical: true, total: total, position: position, span: span,
                describe: { _ in "Pitch: drag the thumb to move up or down, drag its ends to zoom in pitch, or click above or below it to page." },
                minSpan: DocumentSession.pitchSpanLimits.lowerBound,
                onSetPosition: { p in setTop(p, limits, span) },
                onPage: { direction in setTop(position + Double(direction) * span, limits, span) },
                onWheelStep: { direction in setTop(position + Double(direction) * span / 4, limits, span) },
                onSetRange: { p, newSpan in setTop(p, limits, min(newSpan, DocumentSession.pitchSpanLimits.upperBound)) })
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { Self.debugTrackFrame = $0 }
            step("chevron.down", help: "Down in pitch, half a view") { setTop(position + span / 2, limits, span) }
        }
        .background(WebTheme.scrollTrack)
    }

    /// Put the view's top `position` below the top of the range (clamped), keeping its height.
    private func setTop(_ position: Double, _ limits: ClosedRange<Double>, _ span: Double) {
        let total = limits.upperBound - limits.lowerBound
        let p = min(max(position, 0), max(total - span, 0))
        var v = document.viewport
        v.logFreqMax = limits.upperBound - p
        v.logFreqMin = v.logFreqMax - span
        document.viewport = v
    }

    private func step(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                .foregroundStyle(WebTheme.scrollArrow)
                .frame(maxWidth: .infinity).frame(height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(help)
    }
}

#if os(macOS)
import AppKit
import IDTAPCanvas

/// A scroll track along either axis. `total` is the full range, `span` the visible part, and
/// `position` how far the visible part starts from the leading edge (the left, or the top).
struct ScrollTrackRepresentable: NSViewRepresentable {
    var vertical = false
    var total: Double
    var position: Double
    var span: Double
    var describe: (Double) -> String = { _ in "" }
    /// The smallest span an end drag may shrink the thumb to.
    var minSpan: Double = 0
    var onSetPosition: (Double) -> Void
    var onPage: (Int) -> Void
    var onWheelStep: ((Int) -> Void)? = nil
    /// An end of the thumb was dragged: the new (position, span), the other end held still.
    var onSetRange: ((Double, Double) -> Void)? = nil

    func makeNSView(context: Context) -> ScrollTrackView { ScrollTrackView() }

    func updateNSView(_ view: ScrollTrackView, context: Context) {
        view.vertical = vertical
        view.onSetPosition = onSetPosition
        view.onPage = onPage
        view.describe = describe
        view.onWheelStep = onWheelStep
        view.onSetRange = onSetRange
        view.minSpan = minSpan
        view.wheelEnabled = UserDefaults.standard.object(forKey: WheelScrolling.storageKey) as? Bool ?? true
        view.set(total: total, position: position, span: span)
    }
}

/// The scroll bar's track and thumb. A press on the thumb drags it: the view moves in small
/// steps (1/40 of the view, each step one jump). A press on either end of the thumb resizes it
/// instead, zooming along the bar's axis with the other end held still (issue #12). A press
/// beside the thumb pages one view that way.
final class ScrollTrackView: NSView {
    var vertical = false { didSet { if vertical != oldValue { needsDisplay = true } } }
    var onSetPosition: ((Double) -> Void)?
    /// −1 toward the leading edge (left / top), +1 toward the trailing edge.
    var onPage: ((Int) -> Void)?
    var describe: ((Double) -> String)?
    /// One wheel notch over the bar: −1 toward the leading edge, +1 toward the trailing edge.
    var onWheelStep: ((Int) -> Void)?
    var wheelEnabled = true
    /// An end drag: the new (position, span), the opposite end held still.
    var onSetRange: ((Double, Double) -> Void)?
    var minSpan: Double = 0

    private(set) var total: Double = 1
    private(set) var position: Double = 0
    private(set) var span: Double = 1
    private var drag: (along: CGFloat, position: Double)?
    /// An end being dragged: which end, where the press was, and the range when it began.
    private enum End { case leading, trailing }
    private var endDrag: (end: End, along: CGFloat, position: Double, span: Double)?
    /// How far an end's grab zone reaches into the thumb, and out past it.
    private let endInside: CGFloat = 7, endOutside: CGFloat = 4
    private let minThumb: CGFloat = 28

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func set(total: Double, position: Double, span: Double) {
        let total = max(total, 0.000_001), span = min(max(span, 0), total)
        guard total != self.total || position != self.position || span != self.span else { return }
        self.total = total; self.position = position; self.span = span
        toolTip = describe?(position)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private var scrollable: Double { max(total - span, 0) }
    private var length: CGFloat { vertical ? bounds.height : bounds.width }
    private func along(_ p: CGPoint) -> CGFloat { vertical ? p.y : p.x }

    var thumbRect: CGRect {
        let w = min(max(length * CGFloat(span / total), minThumb), length)
        let travel = max(length - w, 0)
        let x = scrollable > 0 ? travel * CGFloat(min(max(position, 0), scrollable) / scrollable) : 0
        return vertical
            ? CGRect(x: 3, y: x, width: max(bounds.width - 6, 2), height: w)
            : CGRect(x: x, y: 3, width: w, height: max(bounds.height - 6, 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(WebTheme.scrollTrack).setFill()
        bounds.fill()
        NSColor(white: drag == nil && endDrag == nil ? WebTheme.scrollThumb : WebTheme.scrollThumbHeld, alpha: 1).setFill()
        NSBezierPath(roundedRect: thumbRect, xRadius: 4, yRadius: 4).fill()
    }

    /// The grab zones of the thumb's two ends (empty when nothing can resize).
    private func endRects() -> (leading: CGRect, trailing: CGRect)? {
        guard onSetRange != nil else { return nil }
        let t = thumbRect
        let inside = min(endInside, (vertical ? t.height : t.width) / 3)
        if vertical {
            return (CGRect(x: 0, y: t.minY - endOutside, width: bounds.width, height: endOutside + inside),
                    CGRect(x: 0, y: t.maxY - inside, width: bounds.width, height: endOutside + inside))
        }
        return (CGRect(x: t.minX - endOutside, y: 0, width: endOutside + inside, height: bounds.height),
                CGRect(x: t.maxX - inside, y: 0, width: endOutside + inside, height: bounds.height))
    }

    override func resetCursorRects() {
        addCursorRect(thumbRect, cursor: drag == nil ? .openHand : .closedHand)
        if let ends = endRects() {
            let resize: NSCursor = vertical ? .resizeUpDown : .resizeLeftRight
            addCursorRect(ends.leading, cursor: resize)
            addCursorRect(ends.trailing, cursor: resize)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let thumb = thumbRect
        if let ends = endRects() {
            let end: End? = ends.leading.contains(p) ? .leading : ends.trailing.contains(p) ? .trailing : nil
            if let end {
                endDrag = (end, along(p), position, span)
                needsDisplay = true
                return
            }
        }
        let grab = vertical ? thumb.insetBy(dx: -bounds.width, dy: -2) : thumb.insetBy(dx: -2, dy: -bounds.height)
        if grab.contains(p) {
            drag = (along(p), position)
            needsDisplay = true
        } else {
            let lead = vertical ? thumb.minY : thumb.minX
            onPage?(along(p) < lead ? -1 : 1)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let e = endDrag {
            // The dragged end follows the pointer at the track's scale; the other end stays.
            let p = convert(event.locationInWindow, from: nil)
            let delta = Double((along(p) - e.along) / max(length, 1)) * total
            let lo = minSpan > 0 ? min(minSpan, total) : total / 1000
            var start = e.position, end = e.position + e.span
            switch e.end {
            case .leading: start = min(max(start + delta, 0), end - lo)
            case .trailing: end = max(min(end + delta, total), start + lo)
            }
            let newSpan = end - start
            if abs(start - position) > total / 10_000 || abs(newSpan - span) > total / 10_000 {
                onSetRange?(start, newSpan)
            }
            return
        }
        guard let drag, scrollable > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let thumbLength = vertical ? thumbRect.height : thumbRect.width
        let travel = max(length - thumbLength, 1)
        let raw = drag.position + Double((along(p) - drag.along) / travel) * scrollable
        // Small steps (issue #12): each is one jump, never a slide.
        let step = max(span / 40, 0.000_001)
        let snapped = min(max((raw / step).rounded() * step, 0), scrollable)
        if abs(snapped - position) > step / 100 { onSetPosition?(snapped) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard wheelEnabled, event.momentumPhase == [] else { return }
        let reversed = WheelScrolling.reversed
        if event.hasPreciseScrollingDeltas {
            // Trackpad: the bar's view follows the fingers, as on the timeline (+1 is later in
            // time / lower in pitch). A real swipe, not a graze.
            let (dx, dy) = TimelineView.trackpadCameraMove(event, reversed: reversed)
            let d = vertical ? -dy : dx
            guard abs(d) > 12 else { return }
            onWheelStep?(d > 0 ? 1 : -1)
            return
        }
        // Mouse wheel: either axis moves along the bar.
        var d = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : -event.scrollingDeltaX
        if !reversed { d = -d }
        guard d != 0 else { return }
        onWheelStep?(d > 0 ? -1 : 1)
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        endDrag = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }
}
#endif
