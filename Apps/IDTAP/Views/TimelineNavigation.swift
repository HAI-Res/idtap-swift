import SwiftUI

/// How the bar under the timeline moves the view through the piece. Chosen in Settings.
enum TimelineNavigator: String, CaseIterable, Identifiable {
    /// A miniature of the whole piece with a box for what is on screen. Click to jump there;
    /// drag the box (a dashed outline follows) and the view jumps when you let go.
    case overview
    /// A scroll bar. Dragging the thumb moves the view in quarter-view jumps, clicking the
    /// track pages a whole view, the arrows step half a view.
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
        case .scrollBar: return "Drag the thumb (the view jumps a quarter at a time), click the track to page, or use the arrows."
        }
    }
}

/// The settings, shown in the toolbar popover and in the Settings window (⌘,).
struct SettingsView: View {
    @AppStorage(TimelineNavigator.storageKey) private var navigator = TimelineNavigator.overview

    var body: some View {
        Form {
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
            } footer: {
                Text("Either way the timeline jumps rather than slides. [ and ] also scroll half a view.")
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
            .help("Settings (⌘,)")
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
                duration: duration, start: document.viewport.timeStart, span: span,
                onSetStart: { s in document.centerViewport(on: s + span / 2) },
                onPage: { direction in document.scrollView(byFraction: Double(direction)) })
                .frame(height: height)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { Self.debugTrackFrame = $0 }
            arrow("chevron.right", help: "Scroll right half a view (])") { document.scrollView(byFraction: 0.5) }
        }
        .frame(height: height)
        .background(Color(white: 0.86))
    }

    private func arrow(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(white: 0.25))
                .frame(width: arrowWidth, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

#if os(macOS)
import AppKit

struct ScrollTrackRepresentable: NSViewRepresentable {
    var duration: Double
    var start: Double
    var span: Double
    var onSetStart: (Double) -> Void
    var onPage: (Int) -> Void

    func makeNSView(context: Context) -> ScrollTrackView { ScrollTrackView() }

    func updateNSView(_ view: ScrollTrackView, context: Context) {
        view.onSetStart = onSetStart
        view.onPage = onPage
        view.set(duration: duration, start: start, span: span)
    }
}

/// The scroll bar's track and thumb. A press on the thumb drags it: the view moves in
/// quarter-view steps (each step one jump). A press beside the thumb pages one view that way.
final class ScrollTrackView: NSView {
    var onSetStart: ((Double) -> Void)?
    var onPage: ((Int) -> Void)?

    private(set) var duration: Double = 1
    private(set) var start: Double = 0
    private(set) var span: Double = 1
    private var drag: (x: CGFloat, start: Double)?
    private let minThumb: CGFloat = 28

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func set(duration: Double, start: Double, span: Double) {
        guard duration != self.duration || start != self.start || span != self.span else { return }
        self.duration = duration; self.start = start; self.span = span
        toolTip = "Showing \(clock(start))–\(clock(start + span)). Drag the thumb, or click beside it to page."
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private var scrollable: Double { max(duration - span, 0) }

    var thumbRect: CGRect {
        let w = min(max(bounds.width * CGFloat(span / duration), minThumb), bounds.width)
        let travel = max(bounds.width - w, 0)
        let x = scrollable > 0 ? travel * CGFloat(start / scrollable) : 0
        return CGRect(x: x, y: 3, width: w, height: max(bounds.height - 6, 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.86, alpha: 1).setFill()
        bounds.fill()
        NSColor(white: drag == nil ? 0.55 : 0.42, alpha: 1).setFill()
        NSBezierPath(roundedRect: thumbRect, xRadius: 4, yRadius: 4).fill()
    }

    override func resetCursorRects() {
        addCursorRect(thumbRect, cursor: drag == nil ? .openHand : .closedHand)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let thumb = thumbRect
        if thumb.insetBy(dx: -2, dy: -bounds.height).contains(p) {
            drag = (p.x, start)
            needsDisplay = true
        } else {
            onPage?(p.x < thumb.minX ? -1 : 1)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, scrollable > 0 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let travel = max(bounds.width - thumbRect.width, 1)
        let raw = drag.start + Double((p.x - drag.x) / travel) * scrollable
        // Quarter-view steps: the plot jumps, never slides.
        let step = max(span / 4, 0.001)
        let snapped = min(max((raw / step).rounded() * step, 0), scrollable)
        if abs(snapped - start) > step / 100 { onSetStart?(snapped) }
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func clock(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}
#endif
