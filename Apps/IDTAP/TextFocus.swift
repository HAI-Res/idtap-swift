#if os(macOS)
import AppKit
import IDTAPCanvas

/// The editor's menu shortcuts share keys with text editing (Space, Return, ⌫, Tab, arrows,
/// ⌘C/⌘V/⌘Z) and the menu replaces the system Copy/Paste/Undo items. Every such command goes
/// through `route`: while a text field is being edited the key does what it does in a text
/// field, otherwise it drives the transcription.
@MainActor
enum TextFocus {
    static var textView: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    static func route(text: (NSTextView) -> Void, editor: () -> Void) {
        if let tv = textView { text(tv) } else { editor() }
    }

    /// Escape (#22). In a text field it cancels the edit and gives the keys back to the canvas,
    /// so the next Escape reaches the editor instead of being stuck in the field; otherwise it
    /// runs the editor's Escape (leave the mode, drop pending dots, clear the selection).
    static func escape(in window: NSWindow? = NSApp.keyWindow, editor: () -> Void) {
        guard let tv = window?.firstResponder as? NSTextView else { editor(); return }
        let w0 = tv.window
        // Not `tv.cancelOperation(_:)`: a text view takes that as Complete and opens the
        // word-completion list. Ask the field's delegate first (NumberField puts its value back),
        // else abort the edit, which leaves the field showing its value from before.
        let cancel = #selector(NSResponder.cancelOperation(_:))
        if let field = tv.delegate as? NSTextField {
            if field.delegate?.control?(field, textView: tv, doCommandBy: cancel) != true { field.abortEditing() }
        } else if !tv.isFieldEditor {
            tv.window?.makeFirstResponder(nil)   // a multi-line text view: just leave it
        }
        guard let w = w0 ?? window else { return }
        func canvas(_ v: NSView) -> NSView? {
            if v is IDTAPCanvas.TimelineView { return v }
            for s in v.subviews { if let c = canvas(s) { return c } }
            return nil
        }
        w.makeFirstResponder(w.contentView.flatMap(canvas))
    }

    static func type(_ s: String, into tv: NSTextView) {
        tv.insertText(s, replacementRange: tv.selectedRange())
    }
}
#endif
