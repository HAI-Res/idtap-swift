// In-app updates on macOS, through Sparkle (docs/RELEASING.md).
//
// A released build checks the feed once a day and on IDTAP ▸ Check for Updates…. The feed is
// `appcast.xml` on the latest published GitHub release; it names one version, its zip and the
// zip's EdDSA signature, which Sparkle checks against SUPublicEDKey before it installs anything.
//
// Sparkle's own windows are not used. They show progress bars and a web view of release notes,
// and this app shows nothing that moves. `StaticUpdateDriver` says the same things with alerts
// and one small panel of plain text.
//
// Only a build made by scripts/release-macos.sh updates itself (Info.plist `IDTAPUpdates` = YES).
// A local build has no real version number and would always be offered the latest release.

#if os(macOS)
import AppKit
import Sparkle

@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()

    private static func info(_ key: String) -> String {
        (Bundle.main.infoDictionary?[key] as? String) ?? ""
    }

    /// Whether this build updates itself: a release build with a feed and a key.
    let enabled = Updates.info("IDTAPUpdates") == "YES"
        && !Updates.info("SUFeedURL").isEmpty && !Updates.info("SUPublicEDKey").isEmpty

    /// For the end-to-end update test (docs/RELEASING.md), and only in a check build made for it
    /// (Info.plist `IDTAPUpdateSelfTest` = YES; a release has NO): with IDTAP_UPDATE_SELFTEST=1 in
    /// the environment the app checks at launch and takes the first button of every update alert,
    /// and IDTAP_UPDATE_FEED names the feed to read.
    static let selfTest = Updates.info("IDTAPUpdateSelfTest") == "YES"
        && ProcessInfo.processInfo.environment["IDTAP_UPDATE_SELFTEST"] == "1"

    private var updater: SPUUpdater?
    private let driver = StaticUpdateDriver()

    func start() {
        guard enabled, updater == nil else { return }
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do {
            try u.start()
            updater = u
            if Updates.selfTest { u.checkForUpdates() }
        } catch {
            NSLog("IDTAP: updates are off: %@", error.localizedDescription)
        }
    }

    func check() {
        guard let updater, updater.canCheckForUpdates else { return }
        updater.checkForUpdates()
    }

    /// The feed is the one built into the app. Answering here means a `SUFeedURL` left in the app's
    /// preferences (which Sparkle would otherwise prefer) cannot point a release somewhere else.
    func feedURLString(for updater: SPUUpdater) -> String? {
        if Updates.selfTest, let feed = ProcessInfo.processInfo.environment["IDTAP_UPDATE_FEED"] { return feed }
        return (Bundle.main.infoDictionary?["SUFeedURL"] as? String)
    }
}

/// Sparkle's questions and progress as alerts and one text panel. Sparkle calls it on the main thread.
final class StaticUpdateDriver: NSObject, SPUUserDriver {
    private var panel: NSPanel?
    private var label: NSTextField?
    private var buttons: [NSButton] = []
    private var actions: [() -> Void] = []
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    private var shownText = ""
    private var whenActive: NSObjectProtocol?

    // What the driver needs from the app around it. The tests (Apps/IDTAPTests) put their own in.
    /// Ask a question with buttons; the answer is the button's index.
    var ask: (_ title: String, _ text: String, _ buttons: [String]) -> Int = { title, text, buttons in
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
    var appIsActive: () -> Bool = { NSApplication.shared.isActive }
    var activate: () -> Void = { NSApplication.shared.activate(ignoringOtherApps: true) }
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    // The panel as the tests see it.
    var statusText: String? { panel?.isVisible == true ? shownText : nil }
    var statusButtons: [String] { buttons.filter { !$0.isHidden }.map(\.title) }
    func pressStatusButton(_ index: Int) { buttonPressed(buttons[index]) }

    var appName = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "IDTAP"
    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    // MARK: the text panel

    /// Show the panel with `text` and up to two buttons, right to left. A button's action runs after
    /// the panel has closed.
    private func status(_ text: String, _ choices: [(String, () -> Void)] = []) {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 96),
                            styleMask: [.titled], backing: .buffered, defer: true)
            p.title = "Software Update"
            p.isReleasedWhenClosed = false
            p.animationBehavior = .none
            p.hidesOnDeactivate = false
            let l = NSTextField(labelWithString: "")
            l.frame = NSRect(x: 20, y: 52, width: 360, height: 22)
            l.lineBreakMode = .byTruncatingTail
            p.contentView?.addSubview(l)
            for i in 0..<2 {
                let b = NSButton(title: "", target: self, action: #selector(buttonPressed(_:)))
                b.tag = i
                b.frame = NSRect(x: 276 - i * 130, y: 12, width: 110, height: 30)
                b.bezelStyle = .rounded
                p.contentView?.addSubview(b)
                buttons.append(b)
            }
            p.center()
            panel = p; label = l
        }
        actions = choices.map { $0.1 }
        for (i, b) in buttons.enumerated() {
            b.isHidden = i >= choices.count
            if i < choices.count { b.title = choices[i].0 }
        }
        setText(text)
        panel?.orderFront(nil)
    }

    private func setText(_ text: String) {
        guard text != shownText else { return }
        shownText = text
        label?.stringValue = text
    }

    private func closeStatus() {
        actions = []
        shownText = ""
        panel?.orderOut(nil)
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        guard sender.tag < actions.count else { return }
        let action = actions[sender.tag]
        closeStatus()
        action()
    }

    private func alert(_ title: String, _ text: String, buttons: [String] = ["OK"]) -> Int {
        if Updates.selfTest {
            NSLog("IDTAP update self-test: %@ | %@ -> %@", title, text, buttons[0])
            return 0
        }
        return ask(title, text, buttons)
    }

    /// Run `ask` now if the person asked for the check or is in the app; otherwise the next time
    /// they come to the app. A daily check must not pull anyone out of another app.
    private func whenInFront(userInitiated: Bool, _ ask: @escaping () -> Void) {
        if let old = whenActive { NotificationCenter.default.removeObserver(old); whenActive = nil }
        if userInitiated || appIsActive() || Updates.selfTest {
            if userInitiated { activate() }
            ask()
            return
        }
        whenActive = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, let token = self.whenActive else { return }
            NotificationCenter.default.removeObserver(token)
            self.whenActive = nil
            ask()
        }
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Info.plist turns the daily check on, so Sparkle does not ask. If it ever does: check, send nothing.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        status("Checking for updates…", [("Cancel", cancellation)])
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        offer(version: appcastItem.displayVersionString, informationOnly: appcastItem.isInformationOnlyUpdate,
              critical: appcastItem.isCriticalUpdate, infoURL: appcastItem.infoURL,
              downloaded: state.stage != .notDownloaded, userInitiated: state.userInitiated, reply: reply)
    }

    /// `showUpdateFound`, with what it reads from Sparkle's objects (which a test cannot make).
    func offer(version: String, informationOnly: Bool, critical: Bool, infoURL: URL?, downloaded: Bool,
               userInitiated: Bool, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        closeStatus()
        let name = appName, current = currentVersion
        whenInFront(userInitiated: userInitiated) { [weak self] in
            guard let self else { reply(.dismiss); return }
            if informationOnly {
                let pick = self.alert("\(name) \(version) is available",
                                      "You have \(current). This version is installed by hand.",
                                      buttons: ["Open Download Page", "Later"])
                if pick == 0, let url = infoURL, url.scheme == "https" { self.open(url) }
                reply(.dismiss)
                return
            }
            let install = downloaded ? "Install and Relaunch" : "Download and Install"
            // A critical update can be put off but not skipped.
            let choices = critical ? [install, "Later"] : [install, "Later", "Skip This Version"]
            let pick = self.alert("\(name) \(version) is available",
                                  "You have \(current). Unsaved changes are asked about before \(name) restarts.",
                                  buttons: choices)
            reply(pick == 0 ? .install : pick == 2 ? .skip : .dismiss)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        closeStatus()
        // Sparkle's own words: "up to date", or why a newer version is not offered (it needs a newer macOS).
        let e = error as NSError
        _ = alert(e.localizedDescription, e.localizedRecoverySuggestion ?? "You have \(currentVersion).")
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        closeStatus()
        _ = alert("The update could not be completed", error.localizedDescription)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expected = 0
        received = 0
        status("Downloading the update…", [("Cancel", cancellation)])
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        // Whole megabytes only, so the text changes a few times a second at most.
        let mb = received / 1_000_000
        setText(expected > 0 ? "Downloading the update… \(mb) of \(max(expected / 1_000_000, 1)) MB"
                             : "Downloading the update… \(mb) MB")
    }

    func showDownloadDidStartExtractingUpdate() {
        status("Preparing the update…")
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        setText("Preparing the update… \(Int(progress * 10) * 10)%")
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        closeStatus()
        let pick = alert("The update is ready to install",
                         "Unsaved changes are asked about before \(appName) restarts. "
                         + "With Later, it is installed when you quit \(appName).",
                         buttons: ["Install and Relaunch", "Later"])
        reply(pick == 0 ? .install : .dismiss)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        if applicationTerminated {
            status("Installing the update…")
        } else {
            // The quit was held back (the unsaved-changes prompt). The update installs whenever the
            // app does quit; Install Now asks it to quit again, Later puts this panel away.
            status("The update installs when \(appName) quits.",
                   [("Install Now", retryTerminatingApplication), ("Later", {})])
        }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        closeStatus()
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        if let old = whenActive { NotificationCenter.default.removeObserver(old); whenActive = nil }
        closeStatus()
    }

    func showUpdateInFocus() {
        panel?.orderFront(nil)
        activate()
    }
}
#endif
