import SwiftUI

struct TransportBar: View {
    @Bindable var document: DocumentSession

    var body: some View {
        HStack(spacing: 14) {
            Button(action: { document.nudge(by: -15) }) { Image(systemName: "gobackward.15") }
            Button(action: { document.togglePlay() }) {
                Image(systemName: document.isPlaying ? "pause.fill" : "play.fill").frame(width: 20)
            }
            .keyboardShortcut(.space, modifiers: [])
            Button(action: { document.nudge(by: 15) }) { Image(systemName: "goforward.15") }
            Button(action: { document.goToPreviousPhrase() }) { Image(systemName: "backward.end") }
                .help("Previous phrase")
            Button(action: { document.goToNextPhrase() }) { Image(systemName: "forward.end") }
                .help("Next phrase")

            Text(timeString(document.playheadTime) + " / " + timeString(document.piece?.duration ?? 0))
                .font(.system(.body, design: .monospaced))
                .frame(width: 150, alignment: .leading)

            Divider().frame(height: 18)

            Toggle("Loop", isOn: $document.loopEnabled)
            HStack(spacing: 4) {
                Button("Set A") { document.loopStart = document.playheadTime }
                Button("Set B") { document.loopEnd = document.playheadTime }
                Text(String(format: "%@ – %@", timeString(document.loopStart), timeString(document.loopEnd)))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }

            Divider().frame(height: 18)

            HStack(spacing: 6) {
                Text("Speed").foregroundStyle(.secondary)
                Slider(value: $document.speed, in: 0.25...2, step: 0.05).frame(width: 110)
                Text(String(format: "%.2f×", document.speed)).font(.caption.monospaced()).frame(width: 44)
            }
            HStack(spacing: 6) {
                Text("Transpose").foregroundStyle(.secondary)
                Slider(value: $document.transpositionCents, in: -1200...1200, step: 10).frame(width: 110)
                Text(String(format: "%+.0f¢", document.transpositionCents)).font(.caption.monospaced()).frame(width: 52)
            }

            Spacer()

            Toggle("Metronome", isOn: $document.metronomeEnabled)
            Button(action: { document.stepScroll(-1) }) { Image(systemName: "chevron.left") }
            Button(action: { document.stepScroll(1) }) { Image(systemName: "chevron.right") }
            Button(action: { document.zoom(by: 1.5) }) { Image(systemName: "plus.magnifyingglass") }
            Button(action: { document.zoom(by: 1 / 1.5) }) { Image(systemName: "minus.magnifyingglass") }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .toggleStyle(.checkbox)
    }

    private func timeString(_ t: Double) -> String {
        let m = Int(t) / 60, s = Int(t) % 60, ds = Int((t - floor(t)) * 10)
        return String(format: "%d:%02d.%d", m, s, ds)
    }
}
