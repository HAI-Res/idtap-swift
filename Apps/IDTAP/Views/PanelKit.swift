import SwiftUI

// The bottom panels' building blocks: titled cards set side by side, each a short column of
// rows with the label on the left and the control on the right, so a panel reads at a glance
// and everything fits the panel's height without scrolling.

/// The card colours: a step lighter than the panel in dark mode, white on light.
enum PanelTheme {
    static var card: Color { WebTheme.isMac ? WebTheme.g(0.215, 0.985) : Color(white: 0.17) }
    static var cardBorder: Color { WebTheme.isMac ? WebTheme.g(0.30, 0.80) : Color(white: 0.32) }
    static var header: Color { WebTheme.isMac ? WebTheme.g(0.75, 0.30) : Color(white: 0.8) }
    /// The height a card may use inside the panel.
    static var cardHeight: CGFloat { WebTheme.controlsHeight - 20 }
}

/// A titled card: an SF Symbol and a title over its rows.
struct PanelCard<Content: View>: View {
    let title: String
    var symbol: String? = nil
    var width: CGFloat = 220
    /// Scrolls its rows when they are taller than the card (a long list of tones, say).
    var scrolls = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.6)
            }
            .foregroundStyle(PanelTheme.header)
            if scrolls {
                ScrollView(.vertical) { rows }.scrollIndicators(.automatic)
            } else {
                rows
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: width, height: PanelTheme.cardHeight, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 9).fill(PanelTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(PanelTheme.cardBorder, lineWidth: 1))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 7) { content() }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row: the label on the left, the control on the right.
struct PanelRow<Control: View>: View {
    let label: String
    var help: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(WebTheme.text).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            control()
        }
        .frame(minHeight: 20)
        .tip(help ?? "")
    }
}

/// An on/off row with a small switch.
struct PanelSwitch: View {
    let label: String
    @Binding var isOn: Bool
    var help: String? = nil

    var body: some View {
        PanelRow(label: label, help: help) {
            Toggle("", isOn: $isOn).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
    }
}

/// A slider row with its value printed beside it.
struct PanelSlider: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var readout: String
    var help: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(readout).font(.system(size: 11, design: .monospaced)).foregroundStyle(WebTheme.secondaryText)
            }
            Slider(value: $value, in: range).controlSize(.small)
        }
        .tip(help ?? "")
    }
}

/// A short grey note under the rows.
struct PanelNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(WebTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Cards in a row across the panel, scrolling sideways when the window is narrow.
struct PanelCards<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) { content() }
                .padding(10)
        }
        .scrollIndicators(.automatic)
    }
}
