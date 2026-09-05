import SwiftUI
import IDTAPCanvas

struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @Bindable var document: DocumentSession
    @State private var showMix = false
    @State private var showDisplay = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if document.isReady {
                TimelineHost(document: document)
            } else {
                loading
            }
            Divider()
            TransportBar(document: document)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("‹ Library") { model.closeDocument() }
            Text(document.summary.title).font(.headline).lineLimit(1)
            if let raga = document.summary.ragaName {
                Text(raga).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Mix") { showMix.toggle() }
                .popover(isPresented: $showMix) { MixPanel(document: document).padding().frame(width: 360) }
            Button("Display") { showDisplay.toggle() }
                .popover(isPresented: $showDisplay) { DisplayPanel(document: document).padding().frame(width: 320) }
        }
        .padding(10)
    }

    private var loading: some View {
        VStack(spacing: 10) {
            Text(document.status)
            if document.mediaProgress > 0, document.mediaProgress < 1 {
                ProgressView(value: document.mediaProgress).frame(width: 240)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Hosts the canvas package's timeline. Until `TimelineRepresentable` lands from the canvas
/// worker this shows the viewport numbers so the transport can be exercised end to end.
struct TimelineHost: View {
    @Bindable var document: DocumentSession

    var body: some View {
        TimelinePlaceholder(document: document)
    }
}

struct TimelinePlaceholder: View {
    @Bindable var document: DocumentSession
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(white: 0.12)
            VStack(alignment: .leading, spacing: 6) {
                Text("Timeline (canvas package pending)").foregroundStyle(.white.opacity(0.8))
                Text(String(format: "view %.1f – %.1f s   pitch 2^%.2f – 2^%.2f", document.viewport.timeStart, document.viewport.timeEnd, document.viewport.logFreqMin, document.viewport.logFreqMax))
                    .font(.system(.body, design: .monospaced)).foregroundStyle(.white.opacity(0.7))
                if let p = document.piece {
                    Text("\(p.display.trajectories.count) trajectories, \(p.score.tracks.count) tracks, \(p.score.meterPulses.count) pulses")
                        .foregroundStyle(.white.opacity(0.7))
                }
                if let s = document.spectrogram {
                    Text("spectrogram \(s.rows) × \(s.cols)").foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(12)
            // Block playhead: a one-second-wide bar at floor(time), moved only when the second changes.
            GeometryReader { geo in
                let span = document.viewport.timeSpan
                let x0 = (floor(document.playheadTime) - document.viewport.timeStart) / max(span, 1e-9) * geo.size.width
                let w = max(2, geo.size.width / max(span, 1e-9))
                if x0 >= 0, x0 <= geo.size.width {
                    Rectangle().fill(Color.red.opacity(0.5)).frame(width: w).offset(x: x0)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { location in
            // Click to seek.
        }
    }
}
