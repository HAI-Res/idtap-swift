// Opening the sign-in page in the *system* browser, which is not a detail: Google refuses
// OAuth inside embedded webviews (disallowed_useragent), so the login has to happen in a
// browser the app does not control. That is precisely why the loopback listener exists.

import Foundation
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public final class SystemBrowser: BrowserOpening {
    public init() {}
    public func open(_ url: URL) {
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #elseif canImport(UIKit)
        // iOS reaches sign-in through ASWebAuthenticationSession (see IOSSignIn.swift);
        // this path is the fallback for anything that still opens a plain URL.
        DispatchQueue.main.async { UIApplication.shared.open(url) }
        #endif
    }
}
