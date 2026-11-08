import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Explanations of each part of the editor appear as tooltips: rest the pointer on a control
/// or an area for a moment and a short note says what it does and its shortcuts.
extension View {
    /// A hover tooltip explaining this control or group (SwiftUI views). A control inside it
    /// with its own tooltip shows that one instead.
    func instruction(_ text: String) -> some View { help(text) }

    /// A hover tooltip for an area AppKit draws (the timeline, the overview strip, the scroll
    /// tracks), where SwiftUI's `.help` does not reach: a click-through view laid over the
    /// area carries it, so every click and drag still goes to the area itself.
    func areaTooltip(_ text: String) -> some View {
        #if os(macOS)
        overlay(ToolTipArea(text: text))
        #else
        help(text)
        #endif
    }
}

#if os(macOS)
struct ToolTipArea: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> ToolTipView {
        let v = ToolTipView()
        v.toolTip = text
        return v
    }
    func updateNSView(_ v: ToolTipView, context: Context) {
        if v.toolTip != text { v.toolTip = text }
    }
}

/// Shows its tooltip on hover and takes no clicks: everything passes to the view below.
final class ToolTipView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}
#endif
