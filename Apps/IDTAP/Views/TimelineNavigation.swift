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
/// thumb, which is drawn from the view) only ever jumps.
struct TimelineScrollBar: View {
    @Bindable var document: DocumentSession

    static let height: CGFloat = 18
    private var height: CGFloat { Self.height }
    private let arrowWidth: CGFloat = 22
    private let minThumb: CGFloat = 28

    /// Where the view started when the current thumb drag began.
    @State private var dragStartTime: Double?

    var body: some View {
        let duration = max(document.piece?.duration ?? 0, 0.001)
        let span = min(document.viewport.timeSpan, duration)
        let start = document.viewport.timeStart
        HStack(spacing: 0) {
            arrow("chevron.left", help: "Scroll left half a view ([)") { document.scrollView(byFraction: -0.5) }
            GeometryReader { geo in
                let track = geo.size.width
                let thumbW = min(max(track * span / duration, minThumb), track)
                let travel = max(track - thumbW, 1)
                let scrollable = max(duration - span, 0)
                let thumbX = scrollable > 0 ? travel * start / scrollable : 0
                ZStack(alignment: .leading) {
                    // The track: a click beside the thumb pages one view that way.
                    Rectangle().fill(Color(white: 0.86))
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            document.scrollView(byFraction: location.x < thumbX ? -1 : 1)
                        }
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(white: dragStartTime == nil ? 0.55 : 0.42))
                        .frame(width: thumbW, height: height - 6)
                        .offset(x: thumbX)
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    let origin = dragStartTime ?? start
                                    if dragStartTime == nil { dragStartTime = start }
                                    guard scrollable > 0 else { return }
                                    // Quarter-view steps: the plot jumps, never slides.
                                    let raw = origin + Double(value.translation.width / travel) * scrollable
                                    let step = max(span / 4, 0.001)
                                    let snapped = min(max((raw / step).rounded() * step, 0), scrollable)
                                    if abs(snapped - document.viewport.timeStart) > step / 100 {
                                        document.centerViewport(on: snapped + span / 2)
                                    }
                                }
                                .onEnded { _ in dragStartTime = nil }
                        )
                        .help(timeRange(start, start + span))
                }
                .frame(height: height)
            }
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

    private func timeRange(_ a: Double, _ b: Double) -> String {
        func f(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
        return "Showing \(f(a))–\(f(b)). Drag to move the view."
    }
}
