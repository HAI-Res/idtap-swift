import SwiftUI
import IDTAPCanvas
import IDTAPCore

/// The web editor's arrangement (EditorComponent.vue): nav on top; an upper row with the
/// renderer on the left and the 240-pt control box on the right; the 200-pt controls panel
/// above the 100-pt player bar at the bottom.
struct EditorScreen: View {
    @Environment(AppModel.self) private var model
    @Bindable var document: DocumentSession
    @AppStorage("studio.swara.idtap.controlsMode") private var controlsMode = "Synthesis"
    @AppStorage("studio.swara.idtap.controlsShown") private var controlsShown = true

    var body: some View {
        VStack(spacing: 0) {
            NavBarView()
            HStack(spacing: 0) {
                rendererArea
                ControlBoxView(document: document)
                    .frame(width: WebTheme.controlBoxWidth)
            }
            .frame(maxHeight: .infinity)
            if controlsShown {
                ControlsPanelView(document: document, mode: controlsMode)
                    .frame(height: WebTheme.controlsHeight)
            }
            PlayerBar(document: document, controlsMode: $controlsMode, controlsShown: $controlsShown)
                .frame(height: WebTheme.playerHeight)
        }
        .background(WebTheme.black)
        .font(WebTheme.font())
    }

    /// Renderer.vue: the mode-tile row, then the plot with the x axis on top and the y axis on
    /// the left, zoom corner boxes, and the overview strip standing in for the scrollbar.
    private var rendererArea: some View {
        VStack(spacing: 0) {
            ModeRow(document: document)
                .frame(height: WebTheme.modeTileSize)
                .background(WebTheme.panel)
            if document.isReady {
                TimelineHost(document: document)
            } else {
                VStack(spacing: 10) {
                    Text(document.status).foregroundStyle(WebTheme.text)
                    if document.mediaProgress > 0, document.mediaProgress < 1 {
                        ProgressView(value: document.mediaProgress).frame(width: 240)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// ModeSelector.vue: square tiles with the mode's initial; selected tile is #404d43.
struct ModeRow: View {
    @Bindable var document: DocumentSession

    private let modes: [(DocumentSession.EditMode, String, String)] = [
        (.select, "T", "Trajectory: select, drag points, context menus"),
        (.draw, "S", "Series: click points, ⏎ commits a trajectory"),
        (.phraseDivisions, "P", "Phrase divisions: click to add, click a division to remove"),
        (.meter, "M", "Meter: drag pulses"),
        (.chikaris, "C", "Chikari: click to add, click one to remove"),
        (.region, "R", "Region: drag to set the loop"),
    ]

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(modes, id: \.0) { mode, letter, help in
                    Text(letter)
                        .font(WebTheme.font(11))
                        .foregroundStyle(document.editMode == mode ? Color.white : Color(white: 0.83))
                        .frame(width: WebTheme.modeTileSize, height: WebTheme.modeTileSize)
                        .background(document.editMode == mode ? WebTheme.tileSelected : WebTheme.panel)
                        .overlay(Rectangle().stroke(Color(white: 0.83), lineWidth: 1))
                        .contentShape(Rectangle())
                        .onTapGesture { document.editMode = mode }
                        .help(help)
                }
            }
            if let tracks = document.piece?.tracks, tracks.count > 1 {
                Text("Instrument:").font(WebTheme.font(11)).foregroundStyle(WebTheme.text)
                HStack(spacing: 0) {
                    ForEach(tracks) { t in
                        Text("\(t.id + 1)")
                            .font(WebTheme.font(11))
                            .foregroundStyle(document.editingTrack == t.id ? Color.white : Color(white: 0.83))
                            .frame(width: WebTheme.modeTileSize, height: WebTheme.modeTileSize)
                            .background(document.editingTrack == t.id ? WebTheme.tileSelected : WebTheme.panel)
                            .overlay(Rectangle().stroke(Color(white: 0.83), lineWidth: 1))
                            .contentShape(Rectangle())
                            .onTapGesture { document.editingTrack = t.id }
                            .help(t.name)
                    }
                }
            }
            if document.piece?.tracks.first(where: { $0.id == document.editingTrack })?.hasSecondString == true {
                Text("String:").font(WebTheme.font(11)).foregroundStyle(WebTheme.text)
                HStack(spacing: 0) {
                    ForEach([(0, "M", "Main string"), (1, "S", "Second string")], id: \.0) { idx, letter, help in
                        Text(letter)
                            .font(WebTheme.font(11))
                            .foregroundStyle(document.editingString == idx ? Color.white : Color(white: 0.83))
                            .frame(width: WebTheme.modeTileSize, height: WebTheme.modeTileSize)
                            .background(document.editingString == idx ? WebTheme.tileSelected : WebTheme.panel)
                            .overlay(Rectangle().stroke(Color(white: 0.83), lineWidth: 1))
                            .contentShape(Rectangle())
                            .onTapGesture { document.editingString = idx }
                            .help(help)
                    }
                }
            }
            Spacer()
            if document.editMode == .draw {
                Text("\(document.pendingPoints.count) points").font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
                Button("Commit ⏎") { document.commitPendingPoints() }.buttonStyle(WebButtonStyle()).disabled(document.pendingPoints.count < 2)
            }
            if let msg = document.lastEditMessage {
                Text(msg).font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText).lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// The 200-pt panel above the player, showing whichever controls the player-bar icon selected
/// (EditorAudioPlayer's ControlsMode).
struct ControlsPanelView: View {
    @Bindable var document: DocumentSession
    var mode: String

    var body: some View {
        ScrollView {
            Group {
                switch mode {
                case "Display": DisplayPanel(document: document)
                case "Tag": LabelsPanel(document: document)
                case "Meter": MeterPanel(document: document)
                case "Download": DownloadPanel(document: document)
                case "Share": SharePanel(document: document)
                case "Tuning": TuningPanel(document: document)
                case "Assemblage": AssemblagePanel(document: document)
                case "Analyze": AnalyzePanel(document: document)
                default: MixPanel(document: document)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(WebTheme.panel)
        .foregroundStyle(WebTheme.text)
        .tint(Color(white: 0.85))
    }
}

struct DownloadPanel: View {
    @Bindable var document: DocumentSession
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Data").font(WebTheme.font(13, weight: .bold))
            Text("JSON and Excel exports come from the server; use the web app's Download panel for now. An offline synthesis render of this piece is available from the Mix panel.")
                .font(WebTheme.font(12)).foregroundStyle(WebTheme.secondaryText)
        }
    }
}

struct SharePanel: View {
    @Bindable var document: DocumentSession
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Share").font(WebTheme.font(13, weight: .bold))
            let link = "https://swara.studio/editor?id=\(document.summary.id)&t=\(Int(document.playheadTime))"
            HStack {
                TextField("", text: .constant(link)).font(WebTheme.font(12))
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                }.buttonStyle(WebButtonStyle())
            }
        }
    }
}

/// The tuning part of the web's tuning-fork panel: Sa frequency, cents per degree, drone levels.
struct TuningPanel: View {
    @Bindable var document: DocumentSession
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tuning").font(WebTheme.font(13, weight: .bold))
                Spacer()
                if document.isEditable {
                    Text("Sa").foregroundStyle(WebTheme.secondaryText)
                    TextField("Hz", value: Binding(get: { document.piece?.fundamental ?? 0 }, set: { document.setSaFrequency($0) }), format: .number.precision(.fractionLength(2)))
                        .frame(width: 80)
                    Button("Reset") { document.resetTunings() }.buttonStyle(WebButtonStyle())
                }
            }
            if let tones = document.piece?.score.tuningTones {
                ForEach(Array(tones.enumerated()), id: \.offset) { i, tone in
                    HStack {
                        Text(tone.label).frame(width: 28, alignment: .leading)
                        Text(String(format: "%.1f Hz", tone.frequency)).font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText).frame(width: 70, alignment: .leading)
                        Slider(value: Binding(get: { Double(document.tuningGains[safe: i] ?? 0) }, set: { document.setTuningGain(i, Float($0)) }), in: 0...1)
                        if document.isEditable {
                            Stepper(value: Binding(get: { document.centsDeviation(at: i) }, set: { document.setCentsDeviation(at: i, $0) }), in: -100...100, step: 1) {
                                Text(String(format: "%+.0f¢", document.centsDeviation(at: i))).font(WebTheme.font(11)).frame(width: 44)
                            }
                        }
                    }
                }
            }
        }
    }
}
