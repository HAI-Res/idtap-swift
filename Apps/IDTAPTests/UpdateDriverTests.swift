// The update interface (Apps/IDTAP/Updates.swift, StaticUpdateDriver) without the app running and
// without Sparkle doing anything: each test plays Sparkle's side of the conversation and answers the
// alerts itself. What is checked is the contract in Sparkle's SPUUserDriver.h: every reply and
// acknowledgement is called exactly once, with the choice the person made.
//
// This bundle compiles the app's source files it tests (see Apps/project.yml); it does not launch
// the app. A test that needs the whole app would need a hosted bundle.

import AppKit
import Sparkle
import XCTest

@MainActor
final class UpdateDriverTests: XCTestCase {
    private var driver: StaticUpdateDriver!
    private var asked: [(title: String, text: String, buttons: [String])] = []
    private var answer = 0
    private var active = true
    private var opened: [URL] = []

    override func setUp() async throws {
        driver = StaticUpdateDriver()
        driver.appName = "IDTAP"   // the bundle here is xctest
        asked = []; answer = 0; active = true; opened = []
        driver.ask = { [unowned self] title, text, buttons in
            self.asked.append((title, text, buttons))
            return self.answer
        }
        driver.appIsActive = { [unowned self] in self.active }
        driver.activate = {}
        driver.open = { [unowned self] in self.opened.append($0) }
    }

    override func tearDown() async throws {
        driver.dismissUpdateInstallation()
        driver = nil
    }

    private func offer(informationOnly: Bool = false, critical: Bool = false, infoURL: URL? = nil,
                       downloaded: Bool = false, userInitiated: Bool = true) -> [SPUUserUpdateChoice] {
        var replies: [SPUUserUpdateChoice] = []
        driver.offer(version: "9.9.9", informationOnly: informationOnly, critical: critical, infoURL: infoURL,
                     downloaded: downloaded, userInitiated: userInitiated) { replies.append($0) }
        return replies
    }

    private func becomeActive() {
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApplication.shared)
    }

    func testEachButtonOfAnOfferedUpdateGivesItsChoice() {
        answer = 0
        XCTAssertEqual(offer(), [.install])
        XCTAssertEqual(asked.last?.buttons, ["Download and Install", "Later", "Skip This Version"])
        XCTAssertEqual(asked.last?.title, "IDTAP 9.9.9 is available")
        answer = 1
        XCTAssertEqual(offer(), [.dismiss])
        answer = 2
        XCTAssertEqual(offer(), [.skip])
        XCTAssertEqual(asked.count, 3)
    }

    func testAnUpdateAlreadyDownloadedIsOfferedAsInstallAndRelaunch() {
        XCTAssertEqual(offer(downloaded: true), [.install])
        XCTAssertEqual(asked.last?.buttons.first, "Install and Relaunch")
    }

    func testACriticalUpdateCannotBeSkipped() {
        answer = 1
        XCTAssertEqual(offer(critical: true), [.dismiss])
        XCTAssertEqual(asked.last?.buttons, ["Download and Install", "Later"])
    }

    func testAnInformationOnlyUpdateIsNeverInstalledAndOpensOnlyAnHTTPSPage() {
        XCTAssertEqual(offer(informationOnly: true, infoURL: URL(string: "https://example.org/idtap")), [.dismiss])
        XCTAssertEqual(opened, [URL(string: "https://example.org/idtap")!])
        XCTAssertEqual(offer(informationOnly: true, infoURL: URL(string: "http://example.org/idtap")), [.dismiss])
        XCTAssertEqual(offer(informationOnly: true, infoURL: URL(string: "file:///Applications")), [.dismiss])
        XCTAssertEqual(opened.count, 1, "only the https page was opened")
        answer = 1   // Later
        XCTAssertEqual(offer(informationOnly: true, infoURL: URL(string: "https://example.org/idtap")), [.dismiss])
        XCTAssertEqual(opened.count, 1)
    }

    func testADailyCheckWaitsUntilThePersonIsInTheApp() {
        active = false
        var replies: [SPUUserUpdateChoice] = []
        driver.offer(version: "9.9.9", informationOnly: false, critical: false, infoURL: nil,
                     downloaded: false, userInitiated: false) { replies.append($0) }
        XCTAssertTrue(asked.isEmpty, "nothing is shown while the person is in another app")
        XCTAssertTrue(replies.isEmpty)
        becomeActive()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(replies, [.install])
        becomeActive()
        XCTAssertEqual(asked.count, 1, "asked once, not on every return to the app")
        XCTAssertEqual(replies.count, 1)
    }

    func testADailyCheckAsksAtOnceWhenThePersonIsInTheApp() {
        active = true
        XCTAssertEqual(offer(userInitiated: false), [.install])
    }

    func testAnOfferThatSparkleWithdrawsIsNotShownLater() {
        active = false
        XCTAssertEqual(offer(userInitiated: false), [])
        driver.dismissUpdateInstallation()
        becomeActive()
        XCTAssertTrue(asked.isEmpty)
    }

    func testNoUpdateFoundShowsSparklesReasonAndAcknowledgesOnce() {
        let error = NSError(domain: "SUSparkleErrorDomain", code: 1001, userInfo: [
            NSLocalizedDescriptionKey: "IDTAP 9.9.9 needs a newer macOS",
            NSLocalizedRecoverySuggestionErrorKey: "Update macOS to install it.",
        ])
        var acknowledged = 0
        driver.showUpdateNotFoundWithError(error) { acknowledged += 1 }
        XCTAssertEqual(asked.last?.title, "IDTAP 9.9.9 needs a newer macOS")
        XCTAssertEqual(asked.last?.text, "Update macOS to install it.")
        XCTAssertEqual(acknowledged, 1)
        XCTAssertNil(driver.statusText)
    }

    func testAnUpdaterErrorIsShownAndAcknowledgedOnce() {
        var acknowledged = 0
        driver.showUpdaterError(NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "No network."])) {
            acknowledged += 1
        }
        XCTAssertEqual(asked.last?.text, "No network.")
        XCTAssertEqual(acknowledged, 1)
    }

    func testCancelWhileCheckingCancelsOnce() {
        var cancelled = 0
        driver.showUserInitiatedUpdateCheck { cancelled += 1 }
        XCTAssertEqual(driver.statusText, "Checking for updates…")
        XCTAssertEqual(driver.statusButtons, ["Cancel"])
        driver.pressStatusButton(0)
        XCTAssertEqual(cancelled, 1)
        XCTAssertNil(driver.statusText, "the panel is gone")
    }

    func testTheDownloadIsReportedInWholeMegabytes() {
        var cancelled = 0
        driver.showDownloadInitiated { cancelled += 1 }
        XCTAssertEqual(driver.statusText, "Downloading the update…")
        driver.showDownloadDidReceiveExpectedContentLength(27_080_517)
        driver.showDownloadDidReceiveData(ofLength: 3_400_000)
        XCTAssertEqual(driver.statusText, "Downloading the update… 3 of 27 MB")
        driver.showDownloadDidReceiveData(ofLength: 300_000)
        XCTAssertEqual(driver.statusText, "Downloading the update… 3 of 27 MB")
        driver.showDownloadDidStartExtractingUpdate()
        XCTAssertEqual(driver.statusText, "Preparing the update…")
        XCTAssertEqual(driver.statusButtons, [], "extraction cannot be cancelled")
        driver.showExtractionReceivedProgress(0.47)
        XCTAssertEqual(driver.statusText, "Preparing the update… 40%")
        XCTAssertEqual(cancelled, 0)
    }

    func testReadyToInstallGivesInstallOrLater() {
        var replies: [SPUUserUpdateChoice] = []
        driver.showReady { replies.append($0) }
        XCTAssertEqual(asked.last?.buttons, ["Install and Relaunch", "Later"])
        answer = 1
        driver.showReady { replies.append($0) }
        XCTAssertEqual(replies, [.install, .dismiss])
    }

    /// The unsaved-changes prompt held the quit back: the panel must offer a way on and a way out.
    func testAQuitHeldBackCanBeRetriedOrPutOff() {
        var retried = 0
        driver.showInstallingUpdate(withApplicationTerminated: false) { retried += 1 }
        XCTAssertEqual(driver.statusText, "The update installs when IDTAP quits.")
        XCTAssertEqual(driver.statusButtons, ["Install Now", "Later"])
        driver.pressStatusButton(0)
        XCTAssertEqual(retried, 1)
        XCTAssertNil(driver.statusText)

        driver.showInstallingUpdate(withApplicationTerminated: false) { retried += 1 }
        driver.pressStatusButton(1)
        XCTAssertEqual(retried, 1, "Later does not ask the app to quit")
        XCTAssertNil(driver.statusText)

        driver.showInstallingUpdate(withApplicationTerminated: true) { retried += 1 }
        XCTAssertEqual(driver.statusText, "Installing the update…")
        XCTAssertEqual(driver.statusButtons, [])
    }

    func testAfterTheInstallThePanelIsGoneAndItIsAcknowledgedOnce() {
        driver.showInstallingUpdate(withApplicationTerminated: true) {}
        var acknowledged = 0
        driver.showUpdateInstalledAndRelaunched(true) { acknowledged += 1 }
        XCTAssertEqual(acknowledged, 1)
        XCTAssertNil(driver.statusText)
    }

    func testPermissionIsAnsweredWithoutAskingAndSendsNoProfile() {
        var responses: [SUUpdatePermissionResponse] = []
        driver.show(SPUUpdatePermissionRequest(systemProfile: [])) { responses.append($0) }
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(responses.first?.automaticUpdateChecks, true)
        XCTAssertEqual(responses.first?.sendSystemProfile, false)
        XCTAssertTrue(asked.isEmpty)
    }
}
