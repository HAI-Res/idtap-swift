import SwiftUI

// Closing the window and quitting go through the same unsaved-changes prompt as page
// navigation (AppModel.shouldLeave(for:)). SwiftUI has no hook for either, so on macOS:
// - quitting: the app delegate cancels the quit and shows the prompt; choosing Quit there
//   quits again with `quitApproved` set;
// - closing: `WindowCloseGuard` stands in front of SwiftUI's window delegate, intercepts only
//   `windowShouldClose`, and forwards every other delegate message to the original.

#if os(macOS)
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // No window to show the prompt in: the draft is on disk, so let the quit through.
        guard NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey }) else { return .terminateNow }
        // Refuse now and ask; "Quit" in the prompt quits again, approved. (Not .terminateLater:
        // that runs a nested modal run loop the prompt's main-actor tasks cannot get into.)
        return model.shouldLeave(for: .quit) ? .terminateNow : .terminateCancel
    }
}

@MainActor
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    private static var current: WindowCloseGuard?

    private weak var window: NSWindow?
    private weak var original: NSWindowDelegate?
    private weak var model: AppModel?
    private var bypass = false

    /// Put the guard in front of `window`'s delegate (again, if SwiftUI replaced it).
    static func install(on window: NSWindow, model: AppModel) {
        if let g = current, g.window === window, window.delegate === g { return }
        let g = WindowCloseGuard()
        g.window = window
        g.model = model
        g.original = window.delegate
        window.delegate = g
        current = g
    }

    /// Close the guarded window without asking (the prompt has already been answered).
    static func closeWindowNow() {
        guard let g = current, let window = g.window else { return }
        g.bypass = true
        window.performClose(nil)
        g.bypass = false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !bypass, let model, !model.shouldLeave(for: .closeWindow) { return false }
        return original?.windowShouldClose?(sender) ?? true
    }

    // Everything else goes to SwiftUI's own delegate.
    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let original, original.responds(to: aSelector) { return original }
        return super.forwardingTarget(for: aSelector)
    }
}

/// A zero-size view that installs `WindowCloseGuard` on the window it ends up in.
struct WindowCloseGuardInstaller: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView { Probe(model: model) }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { WindowCloseGuard.install(on: window, model: model) }
    }

    final class Probe: NSView {
        let model: AppModel
        init(model: AppModel) { self.model = model; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { MainActor.assumeIsolated { WindowCloseGuard.install(on: window, model: model) } }
        }
    }
}
#else
@MainActor
enum WindowCloseGuard {
    static func closeWindowNow() {}
}
#endif
