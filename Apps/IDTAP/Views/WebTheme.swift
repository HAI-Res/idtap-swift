import SwiftUI
import IDTAPCanvas

/// The editor's chrome in one of two looks (Settings ▸ Look): the web app's, taken from its
/// stylesheets (black chrome, the #202621 panels with white text, lightgrey-bordered tiles,
/// Avenir), or the Mac look modelled on Logic Pro (neutral greys, the system font, blue for
/// what is on). The plot itself (aliceblue, tan axes) is the same in both. Views that use
/// these are rebuilt when the look changes (EditorScreen keys its content on it).
enum WebTheme {
    static var isMac: Bool { BarAppearance.current == .mac }

    static var black: Color { isMac ? Color(white: 0.12) : .black }
    static var panel: Color { isMac ? Color(white: 0.17) : Color(red: 0x20 / 255, green: 0x26 / 255, blue: 0x21 / 255) } // #202621
    /// The editor accent (playhead, drag handles, selection): #E06C00 in both looks, so the
    /// plot's "where you are / what you hold" colour does not change.
    static let accent = Color(red: 0xe0 / 255, green: 0x6c / 255, blue: 0x00 / 255)
    static var tileSelected: Color { isMac ? Color(white: 0.30) : Color(red: 0x40 / 255, green: 0x4d / 255, blue: 0x43 / 255) } // #404d43
    static var progressTrack: Color { isMac ? Color(white: 0.22) : Color(red: 0x24 / 255, green: 0x24 / 255, blue: 0x24 / 255) } // #242424
    static var button: Color { isMac ? Color(white: 0.30) : Color(red: 0x9c / 255, green: 0x9c / 255, blue: 0x9c / 255) } // scrollDragColor
    static var buttonHover: Color { isMac ? Color(white: 0.36) : Color(red: 0xaa / 255, green: 0xaa / 255, blue: 0xaa / 255) }
    static var buttonText: Color { isMac ? Color(white: 0.92) : .black }
    static let axisBackground = Color(red: 0xf0 / 255, green: 0xf0 / 255, blue: 0xf0 / 255) // #f0f0f0
    static let cornerBox = Color(red: 0.83, green: 0.83, blue: 0.83)                        // lightgray
    static var text: Color { isMac ? Color(white: 0.92) : .white }
    static var secondaryText: Color { isMac ? Color(white: 0.62) : Color(white: 0.75) }
    /// Thin lines between panels.
    static var hairline: Color { isMac ? Color(white: 0.28) : Color(white: 0.3) }

    static let modeTileSize: CGFloat = 30
    static let controlBoxWidth: CGFloat = 240
    static let playerHeight: CGFloat = 100
    static let controlsHeight: CGFloat = 200
    static let axisThickness: CGFloat = 20
    static let scrollBar: CGFloat = 20

    static func font(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
        isMac ? .system(size: size - 1, weight: weight) : .custom("Avenir", size: size).weight(weight)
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
        return s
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
                    .foregroundStyle(.white)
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
            .stroke(Color(white: 0.83), lineWidth: 1)
            .background(RoundedRectangle(cornerRadius: 2).fill(isOn ? Color(white: 0.85) : Color.clear))
            .frame(width: 14, height: 14)
            .overlay {
                if isOn {
                    Image(systemName: "checkmark")
                        .resizable().aspectRatio(contentMode: .fit)
                        .foregroundStyle(.black).frame(width: 9, height: 9)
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
