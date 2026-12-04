import SwiftUI

// Closing a window and quitting go through the same unsaved-changes prompt as page navigation
// (WindowModel.shouldLeave(for:)). SwiftUI has no hook for either, so on macOS:
// - quitting: the app delegate looks for a window with unsaved edits; if there is one, it
//   cancels the quit, brings that window forward and shows its prompt. Choosing Quit there
//   quits again, and the delegate moves on to the next such window, until none is left.
// - closing: each window's `WindowCloseGuard` stands in front of SwiftUI's window delegate,
//   intercepts only `windowShouldClose`, and forwards every other delegate message.

#if os(macOS)
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    /// Never start with no window. Saved window state from a build with a different window
    /// layout restores nothing, and then SwiftUI also skips its usual first window, so the app
    /// would launch with nothing on screen (seen after windows became one-per-piece). If a
    /// launch ends up with no window, open a library window through File ▸ New Window.
    func applicationDidFinishLaunching(_ notification: Notification) {
        Updates.shared.start()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            Self.openWindowIfNone()
        }
    }

    static func openWindowIfNone() {
        guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey }) else { return }
        // The File menu's New Window item (⌘N) runs SwiftUI's openWindow for a library window.
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu,
                  let i = menu.items.firstIndex(where: { $0.keyEquivalent == "n" && $0.keyEquivalentModifierMask == [.command] })
            else { continue }
            menu.performActionForItem(at: i)
            return
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HelperProcesses.stopAll()
        DocumentSession.flushDrafts()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for w in model.windows where w.document?.isDirty == true {
            // A minimized window, or one in a hidden app, comes back to show its prompt. Only a
            // window with no NSWindow at all cannot; its draft is flushed below.
            guard let nsWindow = w.nsWindow else { continue }
            if !w.shouldLeave(for: .quit) {
                if NSApp.isHidden { NSApp.unhide(nil) }
                if nsWindow.isMiniaturized { nsWindow.deminiaturize(nil) }
                w.bringToFront()
                // Refuse now and ask; "Quit" in the prompt quits again. (Not .terminateLater:
                // that runs a nested modal run loop the prompt's main-actor tasks cannot get into.)
                return .terminateCancel
            }
        }
        DocumentSession.flushDrafts()
        return .terminateNow
    }
}

@MainActor
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    private weak var window: NSWindow?
    private weak var original: NSWindowDelegate?
    private weak var model: WindowModel?
    private var bypass = false
    private var closeObserver: NSObjectProtocol?

    /// Put a guard in front of `window`'s delegate for `model` (again, if SwiftUI replaced it),
    /// and tie the model to the window.
    static func install(on window: NSWindow, model: WindowModel) {
        if let g = model.closeGuard, g.window === window, window.delegate === g { return }
        let g = WindowCloseGuard()
        g.window = window
        g.model = model
        g.original = window.delegate
        window.delegate = g
        model.closeGuard = g
        model.nsWindow = window
        // When the window goes, so does its model: the piece closes and the app forgets it.
        g.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated {
                guard let model else { return }
                model.closeDocument()
                model.app.unregister(model)
            }
        }
    }

    deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    /// Close the window without asking (its prompt has already been answered).
    func closeNow() {
        guard let window else { return }
        bypass = true
        window.performClose(nil)
        bypass = false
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

/// A zero-size view that installs this window's `WindowCloseGuard` on the window it lands in.
struct WindowCloseGuardInstaller: NSViewRepresentable {
    let model: WindowModel

    func makeNSView(context: Context) -> NSView { Probe(model: model) }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { WindowCloseGuard.install(on: window, model: model) }
    }

    final class Probe: NSView {
        let model: WindowModel
        init(model: WindowModel) { self.model = model; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { MainActor.assumeIsolated { WindowCloseGuard.install(on: window, model: model) } }
        }
    }
}
#endif
