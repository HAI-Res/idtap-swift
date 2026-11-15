import SwiftUI
import IDTAPCore

// The right-hand inspector is gone (#12). What it held now lives here:
// - the shape tiles, octave, pluck/dampen, slope and vibrato: `SelectionShapeCard`, which pops
//   out beside the selected trajectory;
// - the singer's voice: `VoiceSheet` (Edit Transcription ▸ Singer's Voice…);
// - the keys reference: `InstructionsView` (Help ▸ Keys & Mouse);
// - Playhead Return: Transport ▸ Return Playhead on Pause; pluck/dampen for new sitar
//   trajectories: Edit Transcription.
// Loop, Back to Start and Save are in the control bar; the magnets in the editor bar's Snap;
// Add Recording in the File menu. Uniform Vowel was never connected and is dropped.

/// The shape card: pops out next to the one selected trajectory in Select.
struct SelectionShapeCard: View {
    @Bindable var document: DocumentSession
    static let width: CGFloat = 212

    var body: some View {
        let _ = PerfBodies.hit("SelectionShapeCard")
        TrajSelectPanelView(document: document, compact: true)
            .padding(8)
            .frame(width: Self.width)
            .background(WebTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(WebTheme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
            .foregroundStyle(WebTheme.text)
            .tint(WebTheme.controlTint)
            .font(WebTheme.font())
    }

    /// Where the card goes in a plot of `bounds`, for a trajectory drawn in `traj` (view
    /// coordinates, y down): below it, else above, else beside it; always inside the plot.
    static func origin(for traj: CGRect, card: CGSize, in bounds: CGRect) -> CGPoint {
        let gap: CGFloat = 14, edge: CGFloat = 6
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, bounds.minX + edge), max(bounds.minX + edge, bounds.maxX - card.width - edge)) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, bounds.minY + edge), max(bounds.minY + edge, bounds.maxY - card.height - edge)) }
        let x = clampX(traj.midX - card.width / 2)
        if traj.maxY + gap + card.height <= bounds.maxY - edge { return CGPoint(x: x, y: traj.maxY + gap) }
        if traj.minY - gap - card.height >= bounds.minY + edge { return CGPoint(x: x, y: traj.minY - gap - card.height) }
        // Neither fits: beside it, on the side with more room.
        let right = bounds.maxX - traj.maxX >= traj.minX - bounds.minX
        return CGPoint(x: clampX(right ? traj.maxX + gap : traj.minX - gap - card.width), y: clampY(traj.midY - card.height / 2))
    }
}

#if os(macOS)
/// Edit Transcription ▸ Singer's Voice…: the voice controls that were in the inspector.
struct VoiceSheet: View {
    @Bindable var document: DocumentSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Singer's Voice").font(.headline)
            voiceRows
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 440)
    }

    /// The voice: IDTAP's Klatt voice moved toward the singer by a voice preset (two-pass Klatt
    /// predictor, HAI-Res/autotranscribe-synth-loss), made on this Mac — from all recordings of
    /// the transcription's Singer pooled, or from this recording alone when it has no singer.
    @ViewBuilder private var voiceRows: some View {
        // Singer and Location are the whole transcription's labels now (#18): File ▸
        // Transcription Info… (⌘I) sets them, and the window title shows them.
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
                      ? "Makes a voice from this recording alone (after removing hum). Give the transcription a Singer (and Location) in File ▸ Transcription Info… (⌘I) to pool their recordings on this Mac: a short take alone gives a rough voice. Uses Jon Myers' two-pass Klatt predictor."
                      : "Makes the voice from recordings on this Mac (after removing hum): open phase and bandwidth from \(document.singer.isEmpty ? "-" : "all \(n) of \(document.singer)'s"), tilt and tract from \(document.location.isEmpty ? "the same" : "the \(m) at \(document.location)"). About 2 minutes of singing or more each gives a steady voice. Uses Jon Myers' two-pass Klatt predictor.")
        }
        .padding(.trailing, 4)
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
#endif

/// Help ▸ Keys & Mouse.
struct KeysReferenceSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstructionsView()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 460)
    }
}

/// TrajSelectPanel.vue: a grid of square shape tiles (four per row), octave shift, and the
/// pluck / dampen / grouped checkboxes for the selection.
struct TrajSelectPanelView: View {
    @Bindable var document: DocumentSession
    /// In the pop-out card: no name line for the selected trajectory (it is right there).
    var compact = false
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
        let current = (document.shapePickRetypes ? document.selectedTrajectory?.id : nil) ?? document.drawShapeID
        VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 4), spacing: 1) {
                ForEach(shapes, id: \.self) { id in
                    ShapeTile(id: id, selected: current == id)
                        .aspectRatio(1, contentMode: .fit)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            document.pickShape(id)
                        }
                        .onHover { inside in
                            if inside { hoveredShape = id } else if hoveredShape == id { hoveredShape = nil }
                        }
                        .tip("\(Trajectory.names[id])\(shapeKey(id)). Click: new trajectories are drawn with this curve; in Select mode it also gives the selected trajectory this shape and lets you drag its dots.")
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
                if !compact { Text(traj.name).font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText) }
                HStack {
                    Button("↑") { document.shiftSelectedOctave(1) }.buttonStyle(WebButtonStyle())
                        .tip("Octave up")
                    Button("↓") { document.shiftSelectedOctave(-1) }.buttonStyle(WebButtonStyle())
                        .tip("Octave down")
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
                Text("Click a trajectory to select it, or drag a box on empty space; its shape card pops out beside it. Press a shape (or 1–8) to edit it: then drag its dots (applied on release); ←→ nudge the selected dot, ↑↓ pitch, ⇧ snaps to the raga, ⌥ ×5.")
                Text("Right-click trajectories, divisions and chikaris for the full menus. ⌘Z undo, ⌘C/⌘V copy and paste at the playhead, ⌘S save.")
                Text("Nothing on screen slides: while playing the playhead steps a second at a time, and the view jumps when it leaves. While paused, a line marks the playhead's exact time.")
            }
            .font(.callout)
        }
    }
}
