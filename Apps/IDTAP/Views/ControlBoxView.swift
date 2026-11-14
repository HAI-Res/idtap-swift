import SwiftUI
import IDTAPCore

/// The right-hand panel, in labelled sections: Playback, Snapping, (Vocal), Save, Shape, and
/// a collapsible keyboard and mouse reference.
struct ControlBoxView: View {
    @Bindable var document: DocumentSession
    @AppStorage("studio.swara.idtap.keysReferenceOpen") private var keysOpen = false

    private var isVocal: Bool {
        document.piece?.tracks.contains(where: { $0.instrument == .vocalMale || $0.instrument == .vocalFemale }) == true
    }

    var body: some View {
        let _ = PerfBodies.hit("ControlBoxView")
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                section("Playback")
                row("Loop", isOn: $document.loopEnabled)
                    .tip("Repeat the loop region while playing; play starts at its start. Drag along the ruler to set the region.")
                row("Playhead Return", isOn: $document.playheadReturn)
                    .tip("When you pause, the playhead jumps back to where you pressed play.")
                Button("Back to Start") { document.seek(to: 0) }
                    .buttonStyle(WebButtonStyle())
                    .tip("Move the playhead to the beginning of the piece")

                section("Snapping")
                row("Meter Magnet", isOn: $document.meterMagnet)
                    .tip("Arrow-key nudges of a selected point in time snap to the meter's pulses.")
                row("Sargam Magnet", isOn: $document.sargamMagnet)
                    .tip("Dragged or nudged points snap to the raga's notes.")

                if isVocal {
                    section("Vocal")
                    row("Uniform Vowel", isOn: $document.uniformVowel)
                        .tip("Not connected in this app yet: switching it has no effect.")
                }

                if document.localFileURL != nil {
                    section("Recording")
                    HStack(spacing: 8) {
                        Text(document.recordingFileName ?? "None")
                            .font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        #if os(macOS)
                        if document.recordingFileName == nil {
                            Button("Add…") {
                                if let url = RecordingPicker.choose() { Task { await document.addRecording(from: url) } }
                            }
                            .buttonStyle(WebButtonStyle())
                            .tip("Choose an audio file on this Mac to play with this transcription; it is copied in beside it (File ▸ Add Recording…). It can't be replaced afterwards.")
                        }
                        #endif
                    }
                    .padding(.trailing, 4)
                    #if os(macOS)
                    if isVocal, document.recordingFileName != nil { voiceRows }
                    #endif
                }

                section("Save")
                HStack(spacing: 8) {
                    Button("Save") { Task { await document.save() } }
                        .buttonStyle(WebButtonStyle())
                        .disabled(!document.canSave)
                        .tip("Save your edits to swara.studio (⌘S)")
                    saveStatus
                }
                .tip(document.localFileURL != nil
                      ? "Save writes your edits back to the file on this Mac (⌘S)."
                      : "Save sends your edits to swara.studio (⌘S). Edits are also kept as a draft on this Mac.")

                section("Shape")
                TrajSelectPanelView(document: document)

                Divider().background(WebTheme.hairline).padding(.top, 6)
                DisclosureGroup(isExpanded: $keysOpen) {
                    InstructionsView().padding(.top, 4)
                } label: {
                    Text("Keys & Mouse").font(WebTheme.font(11, weight: .semibold)).foregroundStyle(WebTheme.secondaryText)
                }
            }
            .padding(8)
        }
        .background(WebTheme.panel)
        .foregroundStyle(WebTheme.text)
        .tint(WebTheme.controlTint)
    }

    /// One short line: what state the piece is in with respect to saving.
    @ViewBuilder private var saveStatus: some View {
        if document.localFileURL != nil {
            Text(document.isDirty ? "Unsaved changes (⌘S saves to this Mac)" : "Saved on this Mac")
                .font(WebTheme.font(11)).foregroundStyle(document.isDirty ? WebTheme.text : WebTheme.secondaryText)
        } else if document.isDirty, document.canSave {
            Label("Unsaved changes", systemImage: "circle.fill")
                .labelStyle(StatusLabelStyle(color: Color(red: 0.95, green: 0.6, blue: 0.2)))
        } else if !document.canSave {
            Text(DemoPiece.isDemo(document.summary.id) || document.summary.id.hasPrefix("local:")
                 ? "Can't be saved (not on swara.studio)" : "Read-only for you")
                .font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
        } else if !document.loadedDateModifiedText.isEmpty {
            Text("Saved \(document.loadedDateModifiedText)").font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
        } else {
            Text("Not saved yet").font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
        }
    }

    #if os(macOS)
    /// The voice: IDTAP's Klatt voice moved toward the singer by a voice preset (two-pass Klatt
    /// predictor, HAI-Res/autotranscribe-synth-loss), made on this Mac — from all recordings of
    /// the transcription's Singer pooled, or from this recording alone when it has no singer.
    @ViewBuilder private var voiceRows: some View {
        LabelField(title: "Singer", value: document.singer, known: LocalLibrary.singers(),
                   help: "Who sings in this recording. Transcriptions with the same singer share open phase and bandwidth, made from all their recordings together.") {
            document.setSinger($0)
        }
        LabelField(title: "Location", value: document.location, known: LocalLibrary.locations(),
                   help: "Where this recording was made: room, mic or source (e.g. \"Memorial Dr\", \"AIR broadcast\"). Tilt and vocal-tract scale follow the recording chain more than the singer, so they are made from the singer's recordings at this location only.") {
            document.setLocation($0)
        }
        let whose: String = {
            switch document.voiceSource {
            case .pooled(let singer, let location):
                return "Voice of " + [singer, location].filter { !$0.isEmpty }.joined(separator: " · ")
            default: return "Voice of the Recording"
            }
        }()
        row(whose, isOn: $document.useRecordingVoice)
            .disabled(document.recordingVoice == nil)
            .help(document.recordingVoice == nil
                  ? "Make a voice first (the button below)."
                  : "On: the vocal synth sings in the voice made from the recordings. Off: IDTAP's default voice. Switch while playing to compare.")
        HStack(spacing: 8) {
            if document.voiceMaker.isRunning {
                ProgressView().controlSize(.small)
                Text(document.voiceMaker.phase).font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText).lineLimit(1)
            } else if let v = document.recordingVoice {
                Text(String(format: "open %.2f · tilt %.1f dB · tract ×%.2f · bw ×%.2f", v.openPhase, v.tiltDb, v.tractScale, v.bandwidthScale))
                    .font(WebTheme.font(10)).foregroundStyle(WebTheme.secondaryText).lineLimit(1)
            }
            Spacer()
            let n = document.voiceRecordings.count, m = document.locationRecordings.count
            Button(document.recordingVoice == nil ? "Make Voice" : "Remake") { Task { await document.makeRecordingVoice() } }
                .buttonStyle(WebButtonStyle())
                .disabled(document.voiceMaker.isRunning)
                .help(document.singer.isEmpty && document.location.isEmpty
                      ? "Makes a voice from this recording alone (after removing hum). Give the transcription a Singer (and Location) to pool their recordings on this Mac: a short take alone gives a rough voice. Uses Jon Myers' two-pass Klatt predictor."
                      : "Makes the voice from recordings on this Mac (after removing hum): open phase and bandwidth from \(document.singer.isEmpty ? "-" : "all \(n) of \(document.singer)'s"), tilt and tract from \(document.location.isEmpty ? "the same" : "the \(m) at \(document.location)"). About 2 minutes of singing or more each gives a steady voice. Uses Jon Myers' two-pass Klatt predictor.")
        }
        .padding(.trailing, 4)
    }
    #endif

    private func section(_ title: String) -> some View {
        Text(title.uppercased())
            .font(WebTheme.font(10, weight: .semibold))
            .kerning(0.6)
            .foregroundStyle(WebTheme.secondaryText)
            .padding(.top, 8)
    }

    private func row(_ label: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(label).font(WebTheme.font(12))
            Spacer()
            WebCheckbox(isOn: isOn)
        }
        .padding(.trailing, 4)
    }
}

/// A small coloured dot before a short status text.
private struct StatusLabelStyle: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(color)
            configuration.title.font(WebTheme.font(11)).foregroundStyle(WebTheme.text)
        }
    }
}

/// TrajSelectPanel.vue: a grid of square shape tiles (four per row), octave shift, and the
/// pluck / dampen / grouped checkboxes for the selection.
struct TrajSelectPanelView: View {
    @Bindable var document: DocumentSession
    @State private var hoveredShape: Int?

    private var shapes: [Int] {
        let m = document.piece?.model
        guard let m, m.instrumentation.indices.contains(document.editingTrack) else {
            return Trajectory.names.indices.filter { $0 != 12 }
        }
        return m.instrumentation[document.editingTrack].possibleTrajectoryIDs
    }

    /// " (key 3)" for the first eight tiles (Edit Transcription ▸ Shape).
    private func shapeKey(_ id: Int) -> String {
        shapes.firstIndex(of: id).flatMap { $0 < 8 ? " (key \($0 + 1))" : nil } ?? ""
    }

    private var isSitar: Bool {
        document.piece?.tracks.first(where: { $0.id == document.editingTrack })?.instrument == .sitar
    }

    var body: some View {
        let _ = PerfBodies.hit("TrajSelectPanelView")
        // The highlighted tile: the selected trajectory's shape, else the shape new trajectories
        // are drawn with.
        let current = document.selectedTrajectory?.id ?? document.drawShapeID
        VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 4), spacing: 1) {
                ForEach(shapes, id: \.self) { id in
                    ShapeTile(id: id, selected: current == id)
                        .aspectRatio(1, contentMode: .fit)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            document.drawShapeID = id
                            if document.editMode == .select, !document.selection.isEmpty { document.retypeSelected(to: id) }
                        }
                        .onHover { inside in
                            if inside { hoveredShape = id } else if hoveredShape == id { hoveredShape = nil }
                        }
                        .tip("\(Trajectory.names[id])\(shapeKey(id)). Click: new trajectories are drawn with this curve; in Select mode it also changes the selected trajectory's shape.")
                }
            }
            // The name of the hovered tile, else the highlighted one.
            let shown = hoveredShape ?? current
            if Trajectory.names.indices.contains(shown) {
                Text(Trajectory.names[shown])
                    .font(WebTheme.font(12, weight: hoveredShape == nil ? .semibold : .regular))
                    .foregroundStyle(WebTheme.text)
                    .lineLimit(1)
            }
            if let traj = document.selectedTrajectory {
                Text(traj.name).font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
                HStack {
                    Button("↑") { document.shiftSelectedOctave(1) }.buttonStyle(WebButtonStyle())
                    Button("↓") { document.shiftSelectedOctave(-1) }.buttonStyle(WebButtonStyle())
                    Spacer()
                    if isSitar {
                        Toggle("Pluck", isOn: Binding(get: { traj.articulations["0.00"]?.name == "pluck" },
                                                      set: { document.setPluckSelected($0) })).toggleStyle(.checkbox)
                            .tip("A pluck at the start of the selected trajectory.")
                        Toggle("Dampen", isOn: Binding(get: { traj.articulations.values.contains { $0.name == "dampen" } },
                                                       set: { document.setDampenSelected($0) })).toggleStyle(.checkbox)
                    }
                }
                .font(WebTheme.font(12))
                if traj.sloped {
                    VStack(alignment: .leading, spacing: 4) {
                        NumberRow(label: "Slope", labelWidth: 40, value: traj.slope, range: 0.1...10, step: 0.1, format: "%.2f") {
                            document.setSlopeSelected($0)
                        }
                        Slider(value: Binding(get: { traj.slope }, set: { document.setSlopeSelected($0) }), in: 0.1...10)
                    }
                    .font(WebTheme.font(11))
                }
                if traj.id == 13 { VibratoPanel(document: document) }
            } else if isSitar {
                // Nothing selected: what the next drawn trajectory gets.
                HStack {
                    Toggle("Pluck", isOn: $document.drawPluck).toggleStyle(.checkbox)
                        .tip("New trajectories start with a pluck.")
                    Toggle("Dampen", isOn: $document.drawDampen).toggleStyle(.checkbox)
                        .tip("New trajectories end with a dampen.")
                }
                .font(WebTheme.font(12))
            }
        }
    }
}

/// A miniature of one trajectory shape, drawn from the same shape functions as the model.
struct ShapeTile: View {
    let id: Int
    let selected: Bool
    var body: some View {
        Canvas { ctx, size in
            let inset: CGFloat = 5
            var path = Path()
            let n = 40
            for i in 0...n {
                let x = Double(i) / Double(n)
                let y = ShapeTile.sample(id: id, x: x)
                let p = CGPoint(x: inset + CGFloat(x) * (size.width - 2 * inset),
                                y: size.height - inset - CGFloat(y) * (size.height - 2 * inset))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            ctx.stroke(path, with: .color(WebTheme.text), lineWidth: 1.5)
        }
        .background(selected ? WebTheme.accent.opacity(0.45) : WebTheme.panel)
        .overlay(Rectangle().stroke(WebTheme.isMac ? WebTheme.hairline : Color(white: 0.83), lineWidth: 1))
        .overlay(Rectangle().strokeBorder(selected ? WebTheme.accent : .clear, lineWidth: 2.5))
    }

    /// Normalised height 0…1 of a representative example of each shape id.
    static func sample(id: Int, x: Double) -> Double {
        let lo = 0.25, hi = 0.75
        func cosBend(_ t: Double, _ a: Double, _ b: Double) -> Double { a + ((cos(.pi * (t + 1)) / 2) + 0.5) * (b - a) }
        switch id {
        case 0: return 0.5
        case 1: return cosBend(x, lo, hi)
        case 2: return (lo - hi) * pow(1 - x, 2) + hi
        case 3: return (hi - lo) * pow(x, 2) + lo
        case 4: return x < 1 / 3 ? (lo - hi) * pow(1 - x * 3, 2) + hi : cosBend((x - 1 / 3) / (2 / 3), hi, lo)
        case 5: return x < 2 / 3 ? cosBend(x / (2 / 3), lo, hi) : (lo - hi) * pow((x - 2 / 3) * 3, 2) + hi
        case 6: return x < 0.5 ? cosBend(x * 2, lo, hi) : cosBend((x - 0.5) * 2, hi, lo)
        case 7: return x < 0.5 ? lo : hi
        case 8: return x < 1 / 3 ? lo : (x < 2 / 3 ? hi : 0.5)
        case 9: return [lo, hi, 0.5, hi][min(3, Int(x * 4))]
        case 10: return [lo, hi, lo, hi, 0.5, hi][min(5, Int(x * 6))]
        case 11: return x < 0.5 ? lo : hi
        case 13: return 0.5 + 0.2 * sin(x * 2 * .pi * 3)
        default: return 0.5
        }
    }
}

struct InstructionsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Editor").font(.headline)
            Group {
                Text("Mode tiles (⌘1–⌘5): Select, Draw a series of points (⏎ commits), Phrases (divisions), Meter, Chikari. Drag along the ruler to set the loop.")
                Text("Click a trajectory to select it; shift-drag a box; drag its dots (applied on release); ←→ nudge the selected dot, ↑↓ pitch, ⇧ snaps to the raga, ⌥ ×5.")
                Text("Right-click trajectories, divisions and chikaris for the full menus. ⌘Z undo, ⌘C/⌘V copy and paste at the playhead, ⌘S save.")
                Text("Nothing on screen slides: while playing the playhead steps a second at a time, and the view jumps when it leaves. While paused, a line marks the playhead's exact time.")
            }
            .font(.callout)
        }
    }
}

#if os(macOS)
/// A label typed or picked from those already used on this Mac (Singer, Location). Return or
/// leaving the field applies it.
private struct LabelField: View {
    let title: String
    let value: String
    let known: [String]
    let help: String
    let apply: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(WebTheme.font(11)).foregroundStyle(WebTheme.text).frame(width: 52, alignment: .leading)
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder).font(WebTheme.font(11))
                .focused($focused)
                .onSubmit { apply(text) }
                .onChange(of: focused) { _, f in if !f { apply(text) } }
            if !known.isEmpty {
                Menu {
                    ForEach(known, id: \.self) { name in Button(name) { text = name; apply(name) } }
                } label: { Image(systemName: "chevron.down") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("One already used on this Mac")
            }
        }
        .padding(.trailing, 4)
        .help(help)
        .onAppear { text = value }
        .onChange(of: value) { _, v in if !focused { text = v } }
    }
}
#endif
