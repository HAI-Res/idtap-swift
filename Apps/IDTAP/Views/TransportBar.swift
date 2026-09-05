import SwiftUI

/// The web's audio-player bar: transport, position, loop, speed, transposition, view steps.
struct TransportBar: View {
    @Bindable var document: DocumentSession

    var body: some View {
        HStack(spacing: 10) {
            Group {
                Button(action: { document.seek(to: 0) }) { Image(systemName: "backward.end.alt") }.help("Start")
                Button(action: { document.nudge(by: -15) }) { Image(systemName: "gobackward.15") }.help("Back 15 s")
                Button(action: { document.togglePlay() }) {
                    Image(systemName: document.isPlaying ? "pause.fill" : "play.fill").frame(width: 22)
                }
                .help("Play / pause (space)")
                Button(action: { document.nudge(by: 15) }) { Image(systemName: "goforward.15") }.help("Forward 15 s")
                Button(action: { document.goToPreviousPhrase() }) { Image(systemName: "backward.frame") }.help("Previous phrase (⌘↑)")
                Button(action: { document.goToNextPhrase() }) { Image(systemName: "forward.frame") }.help("Next phrase (⌘↓)")
            }
            .disabled(!document.isReady)

            Text(timeString(document.playheadTime) + " / " + timeString(document.piece?.duration ?? 0))
                .font(.system(.body, design: .monospaced))
                .frame(width: 140, alignment: .leading)

            Divider().frame(height: 18)

            Toggle(isOn: $document.loopEnabled) { Image(systemName: "repeat") }
                .toggleStyle(.button)
                .help("Loop the region (drag on the time axis to set it)")
            Text(document.loopRegion.map { String(format: "%@–%@", timeString($0.0), timeString($0.1)) } ?? "no region")
                .font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)

            Divider().frame(height: 18)

            Image(systemName: "speedometer").foregroundStyle(.secondary)
            Slider(value: $document.speed, in: 0.25...2, step: 0.05).frame(width: 90)
            Text(String(format: "%.2f×", document.speed)).font(.caption.monospaced()).frame(width: 44)
            Button("1×") { document.speed = 1 }.font(.caption)

            Image(systemName: "tuningfork").foregroundStyle(.secondary)
            Slider(value: $document.transpositionCents, in: -1200...1200, step: 10).frame(width: 90)
            Text(String(format: "%+.0f¢", document.transpositionCents)).font(.caption.monospaced()).frame(width: 48)
            Button("0¢") { document.transpositionCents = 0 }.font(.caption)

            Toggle(isOn: $document.metronomeEnabled) { Image(systemName: "metronome") }
                .toggleStyle(.button).help("Metronome on meter pulses")

            Spacer(minLength: 8)

            Group {
                Button(action: { document.stepScroll(-1) }) { Image(systemName: "chevron.left") }.help("Scroll left (←)")
                Button(action: { document.stepScroll(1) }) { Image(systemName: "chevron.right") }.help("Scroll right (→)")
                Button(action: { document.zoom(by: 1.5) }) { Image(systemName: "plus.magnifyingglass") }.help("Zoom in (⌘=)")
                Button(action: { document.zoom(by: 1 / 1.5) }) { Image(systemName: "minus.magnifyingglass") }.help("Zoom out (⌘−)")
            }
            .disabled(!document.isReady)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func timeString(_ t: Double) -> String {
        let m = Int(t) / 60, s = Int(t) % 60, ds = Int((t - floor(t)) * 10)
        return String(format: "%d:%02d.%d", m, s, ds)
    }
}
