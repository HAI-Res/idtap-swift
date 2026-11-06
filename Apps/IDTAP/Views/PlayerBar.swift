import SwiftUI

/// EditorAudioPlayer.vue's player: an 8-pt progress strip, then a row with the recording info
/// on the left, back-15 / play / forward-15 in the middle, and the eight icon boxes on the
/// right that choose what the controls panel shows.
struct PlayerBar: View {
    @Bindable var document: DocumentSession
    @Binding var controlsMode: String
    @Binding var controlsShown: Bool

    /// (icon file, panel mode, caption, tooltip). Each icon carries a caption: the web's bare
    /// icons were hard to tell apart (and the meter icon reads as disabled).
    private let icons: [(String, String, String, String)] = [
        ("specControls", "Display", "Display", "Display settings"),
        ("assemblage", "Assemblage", "Assemblage", "Assemblages"),
        ("tags", "Tag", "Labels", "Phrase and section labels"),
        ("meter", "Meter", "Meter", "Meters"),
        ("download", "Download", "Download", "Download"),
        ("share", "Share", "Share", "Share a link to this moment"),
        ("tuning_fork", "Tuning", "Tuning", "Tuning and drones"),
        ("ruler", "Synthesis", "Mix", "Synthesis and mix"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            progressStrip
            HStack(spacing: 0) {
                info
                    .frame(minWidth: 150, maxWidth: 330, alignment: .leading)
                    .padding(.horizontal, 20)
                Spacer()
                transport
                    .instruction("Play / pause (Space). Jump back or forward 15 s (⌘← ⌘→).",
                                 alignment: .top, offset: CGSize(width: 0, height: -30), maxWidth: 220)
                Spacer()
                HStack(spacing: 0) {
                    ForEach(icons, id: \.1) { file, mode, caption, help in
                        let active = controlsShown && controlsMode == mode
                        Button {
                            if active { controlsShown = false }
                            else { controlsMode = mode; controlsShown = true }
                        } label: {
                            VStack(spacing: 4) {
                                WebIcon(name: file, size: 30)
                                Text(caption).font(WebTheme.font(10, weight: active ? .semibold : .regular))
                                    .foregroundStyle(.white)
                            }
                            .opacity(active ? 1 : 0.65)
                            .frame(width: 66, height: WebTheme.playerHeight - 20)
                            .background(active ? WebTheme.tileSelected : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(width: 70, height: WebTheme.playerHeight - 8)
                        .help(help)
                    }
                    Button {
                        controlsShown.toggle()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: controlsShown ? "chevron.down.square" : "chevron.up.square")
                                .resizable().aspectRatio(contentMode: .fit).foregroundStyle(.white).frame(width: 24, height: 24)
                            Text(controlsShown ? "Hide" : "Show").font(WebTheme.font(10)).foregroundStyle(.white)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: 60, height: WebTheme.playerHeight - 8)
                    .help("Show / hide the controls panel")
                }
                .instruction("Each icon opens its panel above (display, labels, meter, download, share, tuning, mix); click it again to close. Hide / Show folds the panel away.",
                             alignment: .top, offset: CGSize(width: 0, height: -40), maxWidth: 320)
            }
        }
        .background(WebTheme.black)
    }

    /// Click anywhere on the strip to seek; the filled part is the position (one jump per
    /// timer tick, never animated).
    private var progressStrip: some View {
        GeometryReader { geo in
            let dur = max(document.piece?.duration ?? 1, 0.001)
            let frac = min(max(document.playheadTime / dur, 0), 1)
            ZStack(alignment: .leading) {
                WebTheme.progressTrack
                Rectangle().fill(Color(white: 0.83)).frame(width: geo.size.width * frac, height: 6)
                if let r = document.loopRegion {
                    Rectangle().fill(Color.white.opacity(0.25))
                        .frame(width: geo.size.width * (r.1 - r.0) / dur, height: 8)
                        .offset(x: geo.size.width * r.0 / dur)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in document.seek(to: location.x / geo.size.width * dur) }
        }
        .frame(height: 8)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(document.summary.title).font(WebTheme.font(13)).foregroundStyle(.white).lineLimit(1)
            Text([document.summary.ragaName, document.summary.ownerName].compactMap { $0 }.joined(separator: " · "))
                .font(WebTheme.font(12)).foregroundStyle(WebTheme.secondaryText).lineLimit(1)
            HStack(spacing: 10) {
                Text(timeString(document.playheadTime) + " / " + timeString(document.piece?.duration ?? 0))
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(WebTheme.secondaryText)
                Text(String(format: "%.2f×  %+.0f¢", document.speed, document.transpositionCents))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(WebTheme.secondaryText)
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 28) {
            Button { document.nudge(by: -15) } label: {
                VStack(spacing: 3) { WebIcon(name: "back_15", size: 30); Text("−15 s").font(WebTheme.font(10)).foregroundStyle(WebTheme.secondaryText) }
            }
                .buttonStyle(.plain).help("Back 15 s (⌘←)")
            Button { document.togglePlay() } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 2).frame(width: 56, height: 56)
                    WebIcon(name: document.isPlaying ? "pause" : "play", size: 28)
                }
            }
            .buttonStyle(.plain).help("Play / pause (space)")
            Button { document.nudge(by: 15) } label: {
                VStack(spacing: 3) { WebIcon(name: "forward_15", size: 30); Text("+15 s").font(WebTheme.font(10)).foregroundStyle(WebTheme.secondaryText) }
            }
                .buttonStyle(.plain).help("Forward 15 s (⌘→)")
        }
        .disabled(!document.isReady)
    }

    private func timeString(_ t: Double) -> String {
        let m = Int(t) / 60, s = Int(t) % 60, ds = Int((t - floor(t)) * 10)
        return String(format: "%d:%02d.%d", m, s, ds)
    }
}
