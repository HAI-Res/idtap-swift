import SwiftUI

/// On-screen instructions: when switched on (toolbar "?", Settings, or Help ▸ Show
/// Instructions), short notes explain each part of the editor. They never take clicks.
enum Instructions {
    static let storageKey = "studio.swara.idtap.showInstructions"
}

/// A small yellow note. `allowsHitTesting(false)` so it never blocks what it explains.
struct InstructionCallout: View {
    let text: String
    var maxWidth: CGFloat = 250

    var body: some View {
        // A fixed width, so the text wraps at the same width the box is drawn at.
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Color(red: 0.2, green: 0.16, blue: 0.02))
            .multilineTextAlignment(.leading)
            .frame(width: maxWidth - 14, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(red: 1, green: 0.96, blue: 0.76)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(red: 0.79, green: 0.64, blue: 0.15), lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .fixedSize()
            .allowsHitTesting(false)
    }
}

/// Where each floating note goes. Views report their frame (window coordinates) here, and
/// `InstructionLayer`, hosted in a click-through AppKit view on top of the whole window,
/// draws the notes. (A SwiftUI overlay is not enough: the timeline, the overview and the
/// scroll tracks are AppKit views, which draw above SwiftUI's own overlays.)
@Observable @MainActor
final class InstructionStore {
    /// One store per window (WindowModel.notes), handed down through the environment.
    #if os(macOS)
    /// This store's click-through notes layer in its window.
    @ObservationIgnored weak var overlay: NSView?

    /// Keep the notes layer the window's topmost subview (SwiftUI adds AppKit views later,
    /// e.g. when the timeline navigation is switched).
    func bringToFront() {
        guard let overlay, let content = overlay.superview, content.subviews.last !== overlay else { return }
        content.addSubview(overlay, positioned: .above, relativeTo: nil)
    }
    #endif

    struct Entry: Identifiable, Equatable {
        let id: String
        var rect: CGRect
        var alignment: Alignment
        var offset: CGSize
        var maxWidth: CGFloat
    }

    var entries: [String: Entry] = [:]
}

private struct InstructionAnchor: ViewModifier {
    @Environment(InstructionStore.self) private var store
    let text: String
    let alignment: Alignment
    let offset: CGSize
    let maxWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                let entry = InstructionStore.Entry(id: text, rect: rect, alignment: alignment, offset: offset, maxWidth: maxWidth)
                if store.entries[text] != entry { store.entries[text] = entry }
                #if os(macOS)
                store.bringToFront()
                #endif
            }
            .onDisappear { store.entries[text] = nil }
    }
}

extension View {
    /// A floating note for this view while instructions are on (drawn by `InstructionLayer`).
    func instruction(_ text: String, alignment: Alignment = .topLeading,
                     offset: CGSize = .zero, maxWidth: CGFloat = 250) -> some View {
        modifier(InstructionAnchor(text: text, alignment: alignment, offset: offset, maxWidth: maxWidth))
    }
}

/// All floating notes, each laid against its view's frame the way an overlay would be.
struct InstructionLayer: View {
    @AppStorage(Instructions.storageKey) private var shown = false
    let store: InstructionStore

    var body: some View {
        ZStack(alignment: .topLeading) {
            if shown {
                ForEach(store.entries.values.sorted { $0.id < $1.id }) { e in
                    Color.clear
                        .frame(width: max(e.rect.width, 1), height: max(e.rect.height, 1))
                        .overlay(alignment: e.alignment) {
                            InstructionCallout(text: e.id, maxWidth: e.maxWidth).offset(e.offset).padding(4)
                        }
                        .position(x: e.rect.midX, y: e.rect.midY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

#if os(macOS)
import AppKit

/// An NSHostingView that never takes a click: everything passes through to the window below.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
enum InstructionLayerHost {
    /// Put this store's notes layer over the window's content, or keep it the topmost subview.
    static func install(in window: NSWindow, store: InstructionStore) {
        guard let content = window.contentView else { return }
        if let overlay = store.overlay, overlay.superview === content { store.bringToFront(); return }
        let host = PassThroughHostingView(rootView: InstructionLayer(store: store))
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        store.overlay = host
    }
}

/// Installs a window's notes layer on the window it ends up in.
struct InstructionLayerInstaller: NSViewRepresentable {
    let store: InstructionStore

    func makeNSView(context: Context) -> NSView { Probe(store: store) }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { InstructionLayerHost.install(in: window, store: store) }
    }

    final class Probe: NSView {
        let store: InstructionStore
        init(store: InstructionStore) { self.store = store; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { MainActor.assumeIsolated { InstructionLayerHost.install(in: window, store: store) } }
        }
    }
}
#endif

/// A one- or two-line note in the flow of a panel, shown only while instructions are on.
struct InstructionLine: View {
    @AppStorage(Instructions.storageKey) private var shown = false
    let text: String
    var color: Color = Color(red: 1, green: 0.88, blue: 0.5)

    var body: some View {
        if shown {
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The toolbar's "?" switch.
struct InstructionsToggle: View {
    @AppStorage(Instructions.storageKey) private var shown = false

    var body: some View {
        Toggle(isOn: $shown) {
            Label("Instructions", systemImage: shown ? "questionmark.circle.fill" : "questionmark.circle")
        }
        .toggleStyle(.button)
        .help(shown ? "Hide the on-screen instructions" : "Show short instructions for each part of the editor")
    }
}
