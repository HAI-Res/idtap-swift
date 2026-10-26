#if os(macOS)
import AppKit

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

    static func type(_ s: String, into tv: NSTextView) {
        tv.insertText(s, replacementRange: tv.selectedRange())
    }
}
#endif
