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
final class Updates {
    static let shared = Updates()

    /// Whether this build updates itself: a release build with a feed and a key.
    let enabled: Bool = {
        let info = Bundle.main.infoDictionary ?? [:]
        return info["IDTAPUpdates"] as? String == "YES"
            && !((info["SUFeedURL"] as? String) ?? "").isEmpty
            && !((info["SUPublicEDKey"] as? String) ?? "").isEmpty
    }()

    /// For the end-to-end update test (docs/RELEASING.md): with IDTAP_UPDATE_SELFTEST=1 in the
    /// environment the app checks at launch and takes the first button of every update alert.
    static let selfTest = ProcessInfo.processInfo.environment["IDTAP_UPDATE_SELFTEST"] == "1"

    private var updater: SPUUpdater?
    private let driver = StaticUpdateDriver()

    func start() {
        guard enabled, updater == nil else { return }
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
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
}

/// Sparkle's questions and progress as alerts and one text panel. Sparkle calls it on the main thread.
final class StaticUpdateDriver: NSObject, SPUUserDriver {
    private var panel: NSPanel?
    private var label: NSTextField?
    private var button: NSButton?
    private var onCancel: (() -> Void)?
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    private var shownText = ""

    private var appName: String { Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "IDTAP" }
    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    // MARK: the text panel

    private func status(_ text: String, cancel: (() -> Void)? = nil) {
        onCancel = cancel
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 96),
                            styleMask: [.titled], backing: .buffered, defer: true)
            p.title = "Software Update"
            p.isReleasedWhenClosed = false
            p.animationBehavior = .none
            p.hidesOnDeactivate = false
            let l = NSTextField(labelWithString: "")
            l.frame = NSRect(x: 20, y: 52, width: 340, height: 22)
            l.lineBreakMode = .byTruncatingTail
            let b = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
            b.frame = NSRect(x: 276, y: 12, width: 90, height: 30)
            b.bezelStyle = .rounded
            p.contentView?.addSubview(l)
            p.contentView?.addSubview(b)
            p.center()
            panel = p; label = l; button = b
        }
        setText(text)
        button?.isHidden = cancel == nil
        panel?.orderFront(nil)
    }

    private func setText(_ text: String) {
        guard text != shownText else { return }
        shownText = text
        label?.stringValue = text
    }

    private func closeStatus() {
        onCancel = nil
        shownText = ""
        panel?.orderOut(nil)
    }

    @objc private func cancelPressed() {
        let c = onCancel
        closeStatus()
        c?()
    }

    private func alert(_ title: String, _ text: String, buttons: [String] = ["OK"]) -> Int {
        if Updates.selfTest {
            NSLog("IDTAP update self-test: %@ | %@ -> %@", title, text, buttons[0])
            return 0
        }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Info.plist turns the daily check on, so Sparkle does not ask. If it ever does: check, send nothing.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        status("Checking for updates…", cancel: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        closeStatus()
        let version = appcastItem.displayVersionString
        if appcastItem.isInformationOnlyUpdate {
            let pick = alert("\(appName) \(version) is available",
                             "You have \(currentVersion). This version is installed by hand.",
                             buttons: ["Open Download Page", "Later"])
            if pick == 0, let url = appcastItem.infoURL { NSWorkspace.shared.open(url) }
            reply(.dismiss)
            return
        }
        let install = state.stage == .notDownloaded ? "Download and Install" : "Install and Relaunch"
        let pick = alert("\(appName) \(version) is available",
                         "You have \(currentVersion). Unsaved changes are asked about before \(appName) restarts.",
                         buttons: [install, "Later", "Skip This Version"])
        reply(pick == 0 ? .install : pick == 2 ? .skip : .dismiss)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        closeStatus()
        _ = alert("\(appName) is up to date", "\(currentVersion) is the newest version.")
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
        status("Downloading the update…", cancel: cancellation)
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
                         "Unsaved changes are asked about before \(appName) restarts.",
                         buttons: ["Install and Relaunch", "Later"])
        reply(pick == 0 ? .install : .dismiss)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        // Not terminated: the quit was held back, by the unsaved-changes prompt.
        status(applicationTerminated ? "Installing the update…"
                                     : "The update installs when \(appName) quits.")
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        closeStatus()
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        closeStatus()
    }

    func showUpdateInFocus() {
        panel?.orderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
#endif
