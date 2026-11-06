import SwiftUI
import IDTAPCore

/// The web's right-hand control box (#202621, 240 pt): checkbox rows, Reset Audio / Save, the
/// saved time, then the trajectory-select panel with its shape tiles.
struct ControlBoxView: View {
    @Bindable var document: DocumentSession
    @State private var showInstructions = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                row("Loop", isOn: $document.loopEnabled)
                InstructionLine(text: "Repeat the loop region while playing. Set the region in Loop mode.")
                row("Playhead Return", isOn: $document.playheadReturn)
                InstructionLine(text: "When you pause, the playhead jumps back to where you pressed play.")
                row("Meter Magnet", isOn: $document.meterMagnet)
                InstructionLine(text: "Arrow-key nudges of a selected point in time snap to the meter's pulses.")
                row("Sargam Magnet", isOn: $document.sargamMagnet)
                InstructionLine(text: "Dragged or nudged points snap to the raga's notes.")
                if document.piece?.tracks.contains(where: { $0.instrument == .vocalMale || $0.instrument == .vocalFemale }) == true {
                    row("Uniform Vowel", isOn: $document.uniformVowel)
                    InstructionLine(text: "Not connected in this app yet: switching it has no effect.")
                }
                HStack {
                    Button("Reset Audio") { document.seek(to: 0) }.buttonStyle(WebButtonStyle())
                    Button("Save") { Task { await document.save() } }.buttonStyle(WebButtonStyle())
                        .disabled(!document.canSave)
                }
                InstructionLine(text: "Reset Audio puts the playhead back at the start. Save sends your edits to swara.studio (⌘S).")
                Text("Saved: " + (document.loadedDateModifiedText))
                    .font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
                if document.isDirty { Text("unsaved changes").font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText) }
                HStack {
                    Spacer()
                    Button("?") { showInstructions.toggle() }.buttonStyle(WebButtonStyle())
                        .popover(isPresented: $showInstructions) { InstructionsView().padding().frame(width: 380) }
                }
                Divider().background(Color(white: 0.4))
                TrajSelectPanelView(document: document)
            }
            .padding(8)
        }
        .background(WebTheme.panel)
        .foregroundStyle(WebTheme.text)
        .tint(Color(white: 0.85))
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

/// TrajSelectPanel.vue: a grid of square shape tiles (four per row), octave shift, and the
/// pluck / dampen / grouped checkboxes for the selection.
struct TrajSelectPanelView: View {
    @Bindable var document: DocumentSession
    @State private var hoveredShape: Int?
    private let tile = (WebTheme.controlBoxWidth - 16 - 3) / 4

    private var shapes: [Int] {
        let m = document.piece?.model
        guard let m, m.instrumentation.indices.contains(document.editingTrack) else {
            return Trajectory.names.indices.filter { $0 != 12 }
        }
        return m.instrumentation[document.editingTrack].possibleTrajectoryIDs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shape").font(WebTheme.font(11, weight: .semibold)).foregroundStyle(WebTheme.secondaryText)
            InstructionLine(text: "The curve new trajectories are drawn with. In Select mode, with a trajectory selected, a click changes its shape.")
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(tile), spacing: 1), count: 4), spacing: 1) {
                ForEach(shapes, id: \.self) { id in
                    ShapeTile(id: id, selected: document.drawShapeID == id)
                        .frame(width: tile, height: tile)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            document.drawShapeID = id
                            if document.editMode == .select, !document.selection.isEmpty { document.retypeSelected(to: id) }
                        }
                        .onHover { inside in
                            if inside { hoveredShape = id } else if hoveredShape == id { hoveredShape = nil }
                        }
                        .help(Trajectory.names[id])
                }
            }
            // The name of the hovered tile, else the shape new trajectories are drawn with.
            let shown = hoveredShape ?? document.drawShapeID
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
                    if let inst = document.piece?.tracks.first(where: { $0.id == document.editingTrack })?.instrument, inst == .sitar {
                        Toggle("Dampen", isOn: Binding(get: { traj.articulations.values.contains { $0.name == "dampen" } },
                                                       set: { document.setDampenSelected($0) })).toggleStyle(.checkbox)
                    }
                }
                .font(WebTheme.font(12))
                if traj.sloped {
                    HStack {
                        Text("Slope").font(WebTheme.font(11))
                        Slider(value: Binding(get: { traj.slope }, set: { document.setSlopeSelected($0) }), in: 0.1...10)
                    }
                }
                if traj.id == 13 { VibratoPanel(document: document) }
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
            ctx.stroke(path, with: .color(.white), lineWidth: 1.5)
        }
        .background(selected ? WebTheme.tileSelected : WebTheme.panel)
        .overlay(Rectangle().stroke(Color(white: 0.83), lineWidth: 1))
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
                Text("Mode tiles (⌘1–⌘6): Select, Draw a series of points (⏎ commits), Phrases (divisions), Meter, Chikari, Loop (region).")
                Text("Click a trajectory to select it; shift-drag a box; drag its dots (applied on release); ←→ nudge the selected dot, ↑↓ pitch, ⇧ snaps to the raga, ⌥ ×5.")
                Text("Right-click trajectories, divisions and chikaris for the full menus. ⌘Z undo, ⌘C/⌘V copy and paste at the playhead, ⌘S save.")
                Text("Nothing on screen slides: the playhead is a one-second block and the view jumps when it leaves.")
            }
            .font(.callout)
        }
    }
}
