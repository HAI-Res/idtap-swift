import SwiftUI
import IDTAPCanvas

/// The editor's chrome: one look, modelled on Logic Pro (neutral greys, the system font, blue
/// for what is on), in dark or light mode (Settings ▸ Mode). Until #23 there was also a
/// swara.studio look (the web editor's green panels and Avenir); it was merged into this one.
/// The plot itself (aliceblue) is the web editor's. Views that use these are rebuilt when the
/// mode changes (EditorScreen keys its content on it).
enum WebTheme {
    /// Light mode (Settings ▸ Mode).
    static var isLight: Bool { ChromeMode.current.isLight }

    /// A grey: `dark` in dark mode, `light` in light mode.
    static func g(_ dark: Double, _ light: Double) -> Color { Color(white: isLight ? light : dark) }

    static var black: Color { g(0.12, 0.84) }
    static var panel: Color { g(0.17, 0.93) }
    /// The editor accent (playhead, drag handles, selection): #E06C00, the web editor's.
    static let accent = Color(red: 0xe0 / 255, green: 0x6c / 255, blue: 0x00 / 255)
    static var tileSelected: Color { g(0.30, 0.78) }
    static var progressTrack: Color { g(0.22, 0.80) }
    static var button: Color { g(0.30, 0.99) }
    static var buttonHover: Color { g(0.36, 0.90) }
    static var buttonText: Color { g(0.92, 0.12) }
    static let axisBackground = Color(red: 0xf0 / 255, green: 0xf0 / 255, blue: 0xf0 / 255) // #f0f0f0
    static let cornerBox = Color(red: 0.83, green: 0.83, blue: 0.83)                        // lightgray
    static var text: Color { g(0.92, 0.10) }
    static var secondaryText: Color { g(0.62, 0.40) }
    /// Thin lines between panels.
    static var hairline: Color { g(0.28, 0.74) }

    // The chrome around the plot.
    /// The control bar across the top.
    static var controlBar: Color { g(0.13, 0.86) }
    /// The ruler's +/− corner boxes.
    static var corner: Color { g(0.19, 0.86) }
    static var cornerText: Color { g(0.80, 0.25) }
    /// The scroll bars beside the plot.
    static var scrollTrack: Color { g(0.20, 0.86) }
    static var scrollArrow: Color { g(0.75, 0.25) }
    static var scrollThumb: Double { isLight ? 0.55 : 0.45 }
    static var scrollThumbHeld: Double { isLight ? 0.42 : 0.58 }
    /// Checkbox outline and fill, and the tick on the fill.
    static var checkStroke: Color { g(0.83, 0.45) }
    static var checkFill: Color { g(0.85, 0.22) }
    static var checkMark: Color { isLight ? .white : .black }
    /// Tint for SwiftUI controls on the panels.
    static var controlTint: Color { isLight ? Color(white: 0.3) : Color(white: 0.85) }
    /// The SwiftUI colour scheme of the editor's own controls (menus, sliders, pickers).
    static var colorScheme: ColorScheme { isLight ? .light : .dark }

    static let modeTileSize: CGFloat = 30
    static let controlsHeight: CGFloat = 200
    /// The Mix panel is taller: its channel strips need room for a fader.
    static let mixerHeight: CGFloat = 340
    static let axisThickness: CGFloat = 20
    static let scrollBar: CGFloat = 20

    /// The pitch axis's style: grey (the web editor's is tan with black labels).
    static func pitchAxisStyle() -> CanvasStyle {
        var s = canvasStyle()
        s.pitchAxisBackground = CGColor(gray: isLight ? 0.88 : 0.15, alpha: 1)
        s.axisColor = CGColor(gray: isLight ? 0.2 : 0.82, alpha: 1)
        return s
    }

    static func font(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        .system(size: size - 1, weight: weight)
    }

    /// Canvas colours as the web editor's defaults (EditorComponent data()).
    static func canvasStyle() -> CanvasStyle {
        var s = CanvasStyle()
        s.background = CGColor(red: 0xf0 / 255, green: 0xf8 / 255, blue: 0xff / 255, alpha: 1)      // aliceblue
        s.sargamLineColor = CGColor(gray: 0x80 / 255, alpha: 1)                                     // grey
        s.melographColor = CGColor(red: 0, green: 0x64 / 255, blue: 0, alpha: 1)                    // darkgreen
        // An accent, not the web's black: a 50 %-black block read as a disabled region. The same
        // colour marks drag handles and the selection box, so "where you are / what you hold"
        // share one colour. The block still jumps once a second (motion rule).
        s.playheadColor = CGColor(red: 0xe0 / 255, green: 0x6c / 255, blue: 0x00 / 255, alpha: 1)   // #E06C00
        s.playheadAlpha = 0.28
        s.meterPulseColor = CGColor(red: 0x0d / 255, green: 0x3d / 255, blue: 0x0e / 255, alpha: 1)  // #0D3D0E
        s.labelColor = CGColor(gray: 0, alpha: 1)
        s.axisColor = CGColor(gray: 0, alpha: 1)
        s.phraseDivisionColor = CGColor(gray: 0.2, alpha: 1)
        s.sectionStartColor = CGColor(gray: 0, alpha: 1)
        s.pitchAxisBackground = CGColor(red: 0xc4 / 255, green: 0xb1 / 255, blue: 0x8b / 255, alpha: 1)  // tan
        // Divisions as soft bands, not solid rules that look like trajectories.
        s.softPhraseDivisions = true
        s.trackColors = trackPalette.map { CGColor.idtapHex($0) }
        s.selectedTrackColors = selectedTrackPalette.map { CGColor.idtapHex($0) }
        return s
    }

    /// Track colours (#17). The web's are all dark (navy, maroon, plum, olive), so a model
    /// track and a hand track over the same phrase were hard to tell apart; these differ in
    /// hue and stay clear of the playhead's orange and the melograph's green.
    static let trackPalette = ["#1f5bd6", "#d6246e", "#8b3fd9", "#0e9488"]
    static let selectedTrackPalette = ["#5b8cff", "#ff5a9a", "#b77cff", "#2dd4bf"]
    static func trackColor(_ track: Int) -> Color {
        Color(cgColor: CGColor.idtapHex(trackPalette[max(track, 0) % trackPalette.count]))
    }
}

/// One of the web's SVG icons from `Resources/icons`, drawn white on black like the web's
/// brightness filter.
struct WebIcon: View {
    let name: String
    var size: CGFloat = 40
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Resources/icons")
                ?? Bundle.main.url(forResource: name, withExtension: "svg")
                ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Resources/icons")
                ?? Bundle.main.url(forResource: name, withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(WebTheme.isLight ? Color(white: 0.15) : .white)
            } else {
                Image(systemName: "questionmark.square").resizable().aspectRatio(contentMode: .fit).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
}

/// A plain square checkbox, drawn rather than borrowed, so it reads the same on the dark
/// panels as the web app's own checkboxes do.
struct WebCheckbox: View {
    @Binding var isOn: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .stroke(WebTheme.checkStroke, lineWidth: 1)
            .background(RoundedRectangle(cornerRadius: 2).fill(isOn ? WebTheme.checkFill : Color.clear))
            .frame(width: 14, height: 14)
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .resizable().aspectRatio(contentMode: .fit)
                        .foregroundStyle(WebTheme.checkMark).frame(width: 9, height: 9)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
    }
}

/// The web's grey rounded button.
struct WebButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(WebTheme.font(12))
            .foregroundStyle(WebTheme.buttonText)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(configuration.isPressed ? WebTheme.buttonHover : WebTheme.button)
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// Light or dark, for the editor's chrome (the plot stays light either way). Settings ▸ Mode.
enum ChromeMode: String, CaseIterable, Identifiable {
    case dark, light, system
    static let storageKey = "studio.swara.idtap.chromeMode"
    static let defaultValue = ChromeMode.dark
    /// The current mode (IDTAP_CHROME=dark|light|system overrides it for scripted snapshots).
    /// Read on every colour lookup, so cached: the environment once, the setting when the
    /// defaults change (issue #9: reading them each time was ~30 % of the main thread).
    static var current: ChromeMode { SettingsCache.shared.chromeMode }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "Match System"
        }
    }
    var isLight: Bool {
        switch self {
        case .dark: return false
        case .light: return true
        case .system: return SettingsCache.shared.systemIsLight
        }
    }
}

/// The mode and the Mac's appearance, read once and refreshed when they change,
/// instead of on every colour lookup.
final class SettingsCache: @unchecked Sendable {
    static let shared = SettingsCache()
    private(set) var chromeMode = ChromeMode.defaultValue
    private(set) var systemIsLight = false
    private let env = ProcessInfo.processInfo.environment

    private init() {
        refresh()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.refresh()
        }
        #if os(macOS)
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                                                            object: nil, queue: .main) { [weak self] _ in
            // The app's appearance updates after the notification; read it on the next turn.
            DispatchQueue.main.async { self?.refresh() }
        }
        #endif
    }

    func refresh() {
        let d = UserDefaults.standard
        chromeMode = env["IDTAP_CHROME"].flatMap(ChromeMode.init)
            ?? d.string(forKey: ChromeMode.storageKey).flatMap(ChromeMode.init) ?? ChromeMode.defaultValue
        #if os(macOS)
        if Thread.isMainThread {
            systemIsLight = MainActor.assumeIsolated { NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua }
        }
        #endif
    }
}
