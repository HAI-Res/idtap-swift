import SwiftUI
import IDTAPCanvas
import IDTAPCore

/// How the editor looks: the web editor's (dark green tiles, Avenir, the player at the bottom)
/// or a Mac / Logic Pro style (grey, system font, blue for what is on, the control bar at the
/// top). Settings ▸ Look, or the editor bar's View menu, switch it.
enum BarAppearance: String, CaseIterable, Identifiable {
    case web, mac
    static let storageKey = "studio.swara.idtap.barAppearance"
    /// The Mac look is the default.
    static let defaultValue = BarAppearance.mac
    /// The current look (IDTAP_BAR_APPEARANCE=web|mac overrides it for scripted snapshots).
    /// Cached (SettingsCache): it is read on every colour lookup.
    static var current: BarAppearance { SettingsCache.shared.barAppearance }
    var id: String { rawValue }
    var title: String { self == .web ? "swara.studio" : "Mac (Logic-style)" }
}

/// Colours, fonts and shapes for one appearance.
struct BarTheme {
    let mac: Bool
    init(_ a: BarAppearance) { mac = a == .mac }

    /// Logic's "on" blue.
    static let logicBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    private var light: Bool { mac && WebTheme.isLight }
    private func g(_ dark: Double, _ lightValue: Double) -> Color { Color(white: light ? lightValue : dark) }

    var background: Color { mac ? g(0.16, 0.90) : WebTheme.panel }
    var control: Color { mac ? g(0.26, 0.99) : WebTheme.panel }
    var controlHover: Color { mac ? g(0.32, 0.93) : Color(red: 0x30 / 255, green: 0x3a / 255, blue: 0x32 / 255) }
    var active: Color { mac ? Self.logicBlue : WebTheme.tileSelected }
    var border: Color { mac ? (light ? Color(white: 0.76) : Color.clear) : Color(white: 0.55) }
    var activeBorder: Color { mac ? Color.clear : Color(white: 0.9) }
    var text: Color { mac ? g(0.92, 0.12) : .white }
    var secondary: Color { mac ? g(0.62, 0.42) : WebTheme.secondaryText }
    var divider: Color { mac ? g(0.30, 0.72) : Color(white: 0.35) }
    /// The zoom sliders' track and fill.
    var sliderTrack: Color { mac ? g(0.09, 0.80) : Color(white: 0.1) }
    var sliderFill: Color { mac ? g(0.55, 0.45) : Color(white: 0.7) }
    var corner: CGFloat { mac ? 5 : 0 }
    var height: CGFloat { mac ? 36 : WebTheme.modeTileSize + 4 }
    var controlHeight: CGFloat { mac ? 22 : WebTheme.modeTileSize - 4 }
    func font(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        mac ? .system(size: size, weight: weight) : WebTheme.font(size + 0.5, weight: weight)
    }
}

/// Band 2 of the Logic-inspired layout: the editor's own bar, above the timeline.
///
///     Trajectory: Bend ⌄ | Edit ⌄ Functions ⌄ View ⌄ | tools | (draw: Shape ⌄ · points · Commit)
///     | Track ⌄ String ⌄ | … status … | Snap: ⏻ Sargam ⌄ | Drag: Joined ⌄ | ↕ ━━ ↔ ━━
struct EditorBar: View, Equatable {
    @Bindable var document: DocumentSession
    /// The same document is the same bar: its own observation and settings re-render it when
    /// something it shows changes. Without this, every re-render of the editor screen (one
    /// per dot-drag frame) re-rendered the whole bar, ~40 buttons (issue #9).
    nonisolated static func == (a: EditorBar, b: EditorBar) -> Bool { a.document === b.document }
    @AppStorage(BarAppearance.storageKey) private var appearance = BarAppearance.defaultValue
    @State private var renamingTrack = false
    @State private var trackTitle = ""
    /// What Snap turns back on after it was switched off.
    @AppStorage("studio.swara.idtap.snapChoice") private var lastSnap = SnapChoice.sargam.rawValue

    /// IDTAP_BAR_APPEARANCE=web|mac overrides the setting for scripted snapshots.
    private var theme: BarTheme { _ = appearance; return BarTheme(BarAppearance.current) }

    /// Narrow windows drop words before controls: 0 = everything; 1 = tools by icon (the
    /// current one still named in the Mac look) and no status text; 2 = also no "Drag:"
    /// caption and shorter sliders ("Snap" always keeps its name); 3 = also no zoom sliders (pinch and the corner
    /// boxes still zoom) and the selection without its "Trajectory:" caption.
    var body: some View {
        let _ = PerfBodies.hit("EditorBar")
        // Not ViewThatFits: it re-created all four rows on every layout pass, which ran on
        // every hover, drag frame and zoom step (issue #9). FirstFit keeps them alive.
        FirstFit {
            row(0); row(1); row(2); row(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .frame(height: theme.height)
        .background(theme.background)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.divider).frame(height: 1) }
        .foregroundStyle(theme.text)
        .font(theme.font())
    }

    private func row(_ level: Int) -> some View {
        HStack(spacing: 8) {
            selectionMenu(captioned: level < 3)
            divider
            HStack(spacing: 4) { editMenu; functionsMenu; viewMenu }
            divider
            tools(named: level == 0)
            ShapeControl(document: document, theme: theme, named: level < 2, shapes: drawableShapes)
            if document.editMode == .draw { drawControls }
            trackAndString
            Spacer(minLength: 6)
            if level == 0 { status } else { unsavedDot }
            divider
            snap(captioned: true)
            dragMode(captioned: level < 2)
            if level < 3 {
                divider
                ZoomSliders(document: document, theme: theme, width: level < 2 ? 64 : 44)
            }
        }
        .padding(.horizontal, 8)
    }

    private var divider: some View {
        Rectangle().fill(theme.divider).frame(width: 1, height: theme.controlHeight - 4)
    }

    // MARK: Selection ("Region: 2 selected" in Logic)

    private var selectionTitle: (label: String, value: String) {
        switch document.editMode {
        case .meter: return ("Meter", document.pieceInfo.meterCount == 0 ? "none" : "\(document.pieceInfo.meterCount)")
        case .phraseDivisions: return ("Phrase", document.currentPhraseIdx.map { "\($0 + 1)" } ?? "–")
        default: break
        }
        let n = document.selection.count
        if n == 0 { return ("Trajectory", "none selected") }
        if n == 1, let t = document.barSelectedShape {
            return ("Trajectory", t.name + (document.editingTrajectoryID != nil ? " · editing" : "") + (document.selectedDot.map { " · point \($0 + 1)" } ?? ""))
        }
        return ("Trajectories", "\(n) selected")
    }

    private func selectionMenu(captioned: Bool) -> some View {
        let title = selectionTitle
        return BarPopUp(theme: theme, items: { [document] in
            var items = [
                ContextMenuItem("Select Next  (Tab)") { document.tabKey(backwards: false) },
                ContextMenuItem("Select Previous  (⇧Tab)") { document.tabKey(backwards: true) },
                ContextMenuItem("Select None", isEnabled: !document.selection.isEmpty) { document.selection = [] },
            ]
            if !document.selection.isEmpty { items += [.separator] + Self.functionItems(document) }
            return items
        }) {
            HStack(spacing: 4) {
                if captioned { Text(title.label + ":").font(theme.font(12, weight: .semibold)) }
                Text(title.value).foregroundStyle(document.selection.isEmpty ? theme.secondary : theme.text)
            }
        }
        .tip("What is selected. Its menu selects the next or previous trajectory, and holds the selection's actions (also on right-click).")
    }

    // MARK: Edit · Functions · View

    private var editMenu: some View {
        BarMenu(theme: theme) {
            Button("\(document.undoTitle)  ⌘Z") { document.undo() }.disabled(!document.canUndo)
            Button("\(document.redoTitle)  ⇧⌘Z") { document.redo() }.disabled(!document.canRedo)
            Button("Edit History…  ⌥⌘Z") { document.showHistory = true }
            Button("Edit Tradition…") { document.showTradition = true }.disabled(!document.canEditTradition)
            Divider()
            Button("Copy  ⌘C") { document.copySelection() }.disabled(document.selection.isEmpty)
            Button("Paste at Playhead  ⌘V") { document.pasteAtPlayhead() }.disabled(document.clipboard == nil)
            Button("Delete  ⌫") { document.deleteSelection() }.disabled(document.selection.isEmpty)
        } label: { Text("Edit") }
        .disabled(!document.barEditable)
        .tip("Undo, redo, copy, paste and delete")
    }

    private var functionsMenu: some View {
        BarPopUp(theme: theme, items: { [document] in
            document.selection.isEmpty
                ? [ContextMenuItem("Select a trajectory first", isEnabled: false) {}]
                : Self.functionItems(document)
        }) { Text("Functions") }
        .disabled(!document.barEditable)
        .tip("What can be done to the selected trajectory: change its shape, divide or split it, move it an octave, insert silence or a fixed note beside it")
    }

    /// The selected trajectory's right-click menu, plus octave moves. Built only when a menu
    /// opens (it runs to ~100 items with the vowel and consonant lists).
    @MainActor static func functionItems(_ document: DocumentSession) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        if document.selection.count == 1, let id = document.selection.first,
           let traj = document.piece?.display.trajectories.first(where: { $0.id == id }) {
            let menu = document.contextMenu(trajectory: traj, marker: nil, time: document.playheadTime, logFreq: 0)
                .filter { $0.title != "Select" }
            items += menu.drop(while: { $0.isSeparator })
            items.append(.separator)
        }
        items.append(ContextMenuItem("Octave Up") { document.shiftSelectedOctave(1) })
        items.append(ContextMenuItem("Octave Down") { document.shiftSelectedOctave(-1) })
        return items
    }

    private var viewMenu: some View {
        BarMenu(theme: theme) {
            Toggle("Spectrogram", isOn: $document.showSpectrogram)
            Toggle("Pitch Trace (Melograph)", isOn: $document.showMelograph)
            Toggle("Sargam Lines", isOn: $document.showSargamLines)
            Toggle("Sargam Labels", isOn: $document.showLabels)
            Toggle("Vowels and Consonants", isOn: $document.showPhonemes)
            Toggle("Syllables", isOn: $document.showSyllables)
            Toggle("Syllable Text on the Curve", isOn: $document.syllableTextOnCurve)
                .disabled(!document.showSyllables)
            Toggle("Syllable Line at the Bottom", isOn: $document.syllableLane)
                .disabled(!document.showSyllables)
            Toggle("Syllables in Latin Letters", isOn: $document.syllablesInLatin)
                .disabled(!document.showSyllables)
            Toggle("Meter", isOn: $document.showMeter)
            Divider()
            Toggle("Follow Playhead", isOn: $document.followPlayhead)
            Divider()
            Picker("Look", selection: $appearance) {
                ForEach(BarAppearance.allCases) { Text($0.title).tag($0) }
            }
        } label: { Text("View") }
        .tip("What the timeline shows, and this bar's look")
    }

    // MARK: Tools (the mode tiles)

    private func tools(named: Bool) -> some View {
        HStack(spacing: theme.mac ? 2 : 0) {
            ForEach(Array(ModeRow.modes.enumerated()), id: \.offset) { i, info in
                let on = document.editMode == info.mode
                BarButton(theme: theme, on: on, action: { document.editMode = info.mode }) {
                    HStack(spacing: 4) {
                        Image(systemName: info.symbol).font(.system(size: 11, weight: .medium))
                        // The web look names every tool; the Mac look names only the current one.
                        if (named && !theme.mac) || on { Text(info.name).lineLimit(1) }
                    }
                }
                .tip("\(info.name): \(info.help)  (⌘\(i + 1))")
            }
        }
    }

    // MARK: Drawing

    private var drawableShapes: [Int] {
        let shapes = document.barShapes
        guard shapes.indices.contains(document.editingTrack) else {
            return Trajectory.names.indices.filter { $0 != 12 }
        }
        return shapes[document.editingTrack]
    }

    static func drawStyleSymbol(_ style: DocumentSession.DrawStyle) -> String {
        style == .dots ? "point.topleft.down.to.point.bottomright.curvepath" : "scribble"
    }

    private var drawControls: some View {
        HStack(spacing: 6) {
            // How Draw draws: a dropdown of Dots or Curve.
            BarMenu(theme: theme) {
                Picker("Draw with", selection: $document.drawStyle) {
                    ForEach(DocumentSession.DrawStyle.allCases, id: \.self) { style in
                        Label(style == .dots ? "Dots — click the start and end" : "Curve — drag the line freehand",
                              systemImage: Self.drawStyleSymbol(style)).tag(style)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: Self.drawStyleSymbol(document.drawStyle))
                    Text(document.drawStyle.rawValue)
                }
            }
            .tip(document.drawStyle == .dots
                 ? "Draw with Dots: click the start and end of the trajectory (a ladle also its turn); it is made as soon as the shape has its dots. ⌘Z takes a dot back. Click to draw with a Curve instead."
                 : "Draw with a Curve: drag to draw the line freehand; on release it becomes one trajectory of the simplest shape that follows it. Click to draw with Dots instead.")
            if document.drawStyle == .dots {
                let n = DocumentSession.referenceDotCount(document.drawShapeID)
                Text(n.map { "\(document.pendingPoints.count) of \($0) dots" } ?? "\(document.pendingPoints.count) points")
                    .foregroundStyle(theme.secondary).lineLimit(1)
                if n == nil {
                    BarButton(theme: theme, on: false, action: { document.commitPendingPoints() }) { Text("Commit ⏎") }
                        .disabled(document.pendingPoints.count < 2)
                        .tip("Make a trajectory from the clicked points (⏎)")
                }
            }
        }
    }

    // MARK: Track and string

    /// The track you draw and paste on, each with its canvas colour, and the two ways to add
    /// one (#17): an empty track to transcribe by hand, or the model's transcription.
    @ViewBuilder private var trackAndString: some View {
        let tracks = document.barTracks
        let current = tracks.first { $0.id == document.editingTrack }
        BarMenu(theme: theme) {
            if tracks.count > 1 {
                Picker("Track", selection: $document.editingTrack) {
                    ForEach(tracks) { Text("\($0.id + 1) · \($0.name)").tag($0.id) }
                }
                .pickerStyle(.inline).labelsHidden()
                Divider()
            }
            Button("Rename Track…") { trackTitle = document.editingTrackTitle; renamingTrack = true }
                .disabled(!document.isEditable)
            Button("Delete Track…") { [document] in document.showDeleteTrack = true }
                .disabled(!document.isEditable || tracks.count < 2)
            Divider()
            Button("Add Empty Track…") { [document] in document.showAddTrack = true }
                .disabled(!document.isEditable)
            #if os(macOS)
            Button("Transcribe into New Track…") { [document] in document.showModelTrack = true }
                .disabled(!document.isEditable || document.transcribableRecording == nil)
            #endif
        } label: {
            HStack(spacing: 5) {
                Circle().fill(WebTheme.trackColor(document.editingTrack)).frame(width: 8, height: 8)
                Text(tracks.count > 1 ? "Track: \(current.map { "\($0.id + 1) · \($0.name)" } ?? "–")" : "Track")
            }
        }
        .tip("The track you draw and paste on, and adding a track (empty, or the model's transcription)")
        .alert("Rename track \(document.editingTrack + 1)", isPresented: $renamingTrack) {
            TextField("Title", text: $trackTitle)
            Button("Rename") { [document] in document.renameTrack(document.editingTrack, title: trackTitle) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Leave it empty to show the instrument.") }
        if document.barTracks.first(where: { $0.id == document.editingTrack })?.hasSecondString == true {
            BarMenu(theme: theme) {
                Picker("String", selection: $document.editingString) {
                    Text("Main").tag(0); Text("Second").tag(1)
                }
                .pickerStyle(.inline).labelsHidden()
            } label: { Text("String: \(document.editingString == 0 ? "Main" : "Second")") }
            .tip("The string you draw and paste on")
        }
    }

    // MARK: Status

    private var status: some View {
        HStack(spacing: 8) {
            if let msg = document.lastEditMessage {
                Text(msg).foregroundStyle(theme.secondary).lineLimit(1).truncationMode(.tail)
                    .tip(msg)
            }
            if let r = document.loopRegion {
                Text(String(format: "Loop %.2f–%.2f s", r.0, r.1) + (document.loopPending ? " (from next Play)" : ""))
                    .foregroundStyle(theme.secondary).lineLimit(1)
                    .tip(document.loopPending ? "This loop was made while playing; it starts with the next Play." : "The loop: Play starts at its start and repeats it.")
            }
            if document.isDirty {
                HStack(spacing: 4) {
                    Circle().fill(Color(red: 0.95, green: 0.6, blue: 0.2)).frame(width: 6, height: 6)
                    Text("Unsaved").lineLimit(1)
                }
                .tip("This piece has edits that are not saved yet (⌘S saves)")
            }
        }
    }

    @ViewBuilder private var unsavedDot: some View {
        if document.isDirty {
            Circle().fill(Color(red: 0.95, green: 0.6, blue: 0.2)).frame(width: 7, height: 7)
                .tip("This piece has edits that are not saved yet (⌘S saves)")
        }
    }

    // MARK: Snap and Drag

    enum SnapChoice: String, CaseIterable {
        case sargam, meter, both
        var title: String {
            switch self {
            case .sargam: return "Sargam"
            case .meter: return "Meter Pulse"
            case .both: return "Sargam + Meter"
            }
        }
    }

    private var currentSnap: SnapChoice? {
        switch (document.sargamMagnet, document.meterMagnet) {
        case (true, true): return .both
        case (true, false): return .sargam
        case (false, true): return .meter
        default: return nil
        }
    }

    private func apply(_ c: SnapChoice?) {
        document.sargamMagnet = c == .sargam || c == .both
        document.meterMagnet = c == .meter || c == .both
        if let c { lastSnap = c.rawValue }
    }

    private func snap(captioned: Bool) -> some View {
        HStack(spacing: 4) {
            if captioned { Text("Snap:").foregroundStyle(theme.secondary) }
            BarButton(theme: theme, on: currentSnap != nil, action: {
                apply(currentSnap == nil ? (SnapChoice(rawValue: lastSnap) ?? .sargam) : nil)
            }) {
                Image(systemName: "power").font(.system(size: 11, weight: .semibold))
            }
            .tip(currentSnap == nil ? "Snap is off: dots go exactly where you drop them. Click to turn it on." : "Snap is on. Click to turn it off.")
            BarMenu(theme: theme) {
                ForEach(SnapChoice.allCases, id: \.self) { c in
                    Button { apply(c) } label: {
                        if currentSnap == c { Label(c.title, systemImage: "checkmark") } else { Text(c.title) }
                    }
                }
                Divider()
                Button { apply(nil) } label: {
                    if currentSnap == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
                }
            } label: {
                Text(currentSnap?.title ?? "Off").foregroundStyle(currentSnap == nil ? theme.secondary : theme.text)
            }
            .tip("Sargam: a dropped or drawn point lands on the nearest note of the raga. Meter Pulse: ← → step a point from pulse to pulse.")
        }
    }

    private func dragMode(captioned: Bool) -> some View {
        HStack(spacing: 4) {
            if captioned { Text("Drag:").foregroundStyle(theme.secondary) }
            BarMenu(theme: theme) {
                Button { document.moveJoinedNeighbours = true } label: {
                    if document.moveJoinedNeighbours { Label("Joined", systemImage: "checkmark") } else { Text("Joined") }
                }
                Button { document.moveJoinedNeighbours = false } label: {
                    if !document.moveJoinedNeighbours { Label("Detached", systemImage: "checkmark") } else { Text("Detached") }
                }
            } label: { Text(document.moveJoinedNeighbours ? "Joined" : "Detached") }
            .tip("Joined: where two trajectories meet, dragging the dot moves both, so the line stays connected. Detached: only the selected trajectory moves (as on swara.studio).")
        }
    }

    // MARK: Zoom
}

/// The pitch and time zoom sliders. Their own view, so a zoom or scroll (which changes the
/// viewport they read) re-renders them and not the whole editor bar.
struct ZoomSliders: View {
    @Bindable var document: DocumentSession
    let theme: BarTheme
    let width: CGFloat

    var body: some View {
        let tl = document.timeSpanLimits, pl = DocumentSession.pitchSpanLimits
        // Right = zoom in: the slider runs over −log(span).
        let time = Binding<Double>(get: { -log(max(document.viewport.timeSpan, 1e-6)) },
                                   set: { document.setTimeSpan(exp(-$0)) })
        let pitch = Binding<Double>(get: { -log(max(document.viewport.logFreqSpan, 1e-6)) },
                                    set: { document.setPitchSpan(exp(-$0)) })
        HStack(spacing: 10) {
            // Logic's two fit buttons, side by side in one box, left of the sliders.
            HStack(spacing: 0) {
                FitButton(theme: theme, vertical: true) { document.fitPitch() }
                    .tip("Fit pitch: zoom the octaves to the notes in view (or to the selection)")
                Rectangle().fill(theme.secondary.opacity(0.35)).frame(width: 1, height: 14)
                FitButton(theme: theme, vertical: false) { document.fitTime() }
                    .tip("Fit time: show the whole piece (or just the selection)")
            }
            .background(RoundedRectangle(cornerRadius: theme.corner).fill(theme.sliderTrack.opacity(0.6)))
            ZoomSlider(theme: theme, symbol: "arrow.up.and.down", value: pitch,
                       range: -log(pl.upperBound)...(-log(pl.lowerBound)), width: width)
                .tip("Pitch zoom: drag right to see fewer octaves, bigger. Click the icon to zoom out step by step. (Also ⌥ pinch, or the − + boxes at the left of the ruler.)")
            ZoomSlider(theme: theme, symbol: "arrow.left.and.right", value: time,
                       range: -log(tl.upperBound)...(-log(tl.lowerBound)), width: width)
                .tip("Time zoom: drag right to see fewer seconds, wider. Click the icon to zoom out step by step. (Also pinch, ⌘= and ⌘−.)")
        }
    }
}

/// One of the fit buttons: |↔| (time) or the same turned upright (pitch), drawn so it matches
/// Logic's glyphs rather than the nearest SF Symbol.
struct FitButton: View {
    let theme: BarTheme
    let vertical: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            FitGlyph()
                .stroke(hovering ? theme.text : theme.secondary, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                .frame(width: 13, height: 11)
                .rotationEffect(vertical ? .degrees(90) : .zero)
                .frame(width: 26, height: theme.controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// |↔|: a bar at each side and a double arrow between them.
struct FitGlyph: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        let y = r.midY, a = r.width * 0.22, l = r.minX + r.width * 0.2, rt = r.maxX - r.width * 0.2
        p.move(to: CGPoint(x: l, y: y)); p.addLine(to: CGPoint(x: rt, y: y))
        p.move(to: CGPoint(x: l + a, y: y - a)); p.addLine(to: CGPoint(x: l, y: y)); p.addLine(to: CGPoint(x: l + a, y: y + a))
        p.move(to: CGPoint(x: rt - a, y: y - a)); p.addLine(to: CGPoint(x: rt, y: y)); p.addLine(to: CGPoint(x: rt - a, y: y + a))
        return p
    }
}

/// Logic's zoom slider: an icon, then a thin track with a small round knob. Drag or click
/// anywhere on the track; clicking the icon steps one notch out.
struct ZoomSlider: View {
    let theme: BarTheme
    let symbol: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let width: CGFloat
    @State private var hovering = false
    @State private var dragging = false

    private static let knob: CGFloat = 11
    private var fraction: Double {
        guard range.upperBound > range.lowerBound else { return 0 }
        return min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }
    private func set(fraction f: Double) {
        value = range.lowerBound + min(max(f, 0), 1) * (range.upperBound - range.lowerBound)
    }

    var body: some View {
        let _ = PerfBodies.hit("ZoomSlider")
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hovering ? theme.text : theme.secondary)
                .frame(width: 12, height: theme.controlHeight)
                .contentShape(Rectangle())
                .onTapGesture { set(fraction: fraction - 0.1) }
            GeometryReader { geo in
                let usable = max(geo.size.width - Self.knob, 1)
                let x = CGFloat(fraction) * usable
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.sliderTrack)
                        .overlay(Capsule().stroke(theme.divider, lineWidth: 0.5))
                        .frame(height: 4)
                    Capsule().fill(theme.sliderFill)
                        .frame(width: x + Self.knob / 2, height: 4)
                    Circle()
                        .fill(Color(white: dragging ? 1 : (hovering ? 0.96 : (WebTheme.isLight ? 0.99 : 0.84))))
                        .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.45), radius: 1, y: 0.5)
                        .frame(width: Self.knob, height: Self.knob)
                        .offset(x: x)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        set(fraction: Double((g.location.x - Self.knob / 2) / usable))
                    }
                    .onEnded { _ in dragging = false })
            }
            .frame(width: width, height: theme.controlHeight)
        }
        .onHover { hovering = $0 }
        .fixedSize()
    }
}

/// The trajectory shape in the bar: the selected trajectory's shape (else the one new
/// trajectories are drawn with) as a small curve and its name. Click for the shapes; picking
/// one changes the selected trajectory and is used for the next one drawn.
struct ShapeControl: View {
    @Bindable var document: DocumentSession
    let theme: BarTheme
    let named: Bool
    let shapes: [Int]
    @State private var open = false
    @State private var hovered: Int?

    /// The selected trajectory's shape when a pick would change it, else the drawing shape.
    private var retyped: DocumentSession.BarShape? { document.shapePickRetypes ? document.barSelectedShape : nil }
    private var current: Int { retyped?.id ?? document.drawShapeID }
    private func name(_ id: Int) -> String { Trajectory.names.indices.contains(id) ? Trajectory.names[id] : "–" }

    var body: some View {
        let _ = PerfBodies.hit("ShapeControl")
        BarButton(theme: theme, on: open, action: { open.toggle() }) {
            HStack(spacing: 5) {
                ShapeGlyph(id: current, color: open ? .white : theme.text).frame(width: 22, height: 13)
                if named { Text(name(current)).lineLimit(1) }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    .foregroundStyle(open ? Color.white : theme.secondary)
            }
        }
        .disabled(!document.barEditable)
        .tip(retyped == nil
             ? "Shape: \(name(current)). Choose the curve new trajectories are drawn with; with one trajectory selected it changes its shape."
             : "Shape of the selected trajectory: \(name(current)). Click to change it.")
        .popover(isPresented: $open, arrowEdge: .bottom) { palette }
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(retyped == nil ? "Shape for new trajectories" : "Change the selected trajectory's shape")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(50), spacing: 4), count: 4), spacing: 4) {
                ForEach(shapes, id: \.self) { id in
                    let on = id == current
                    ShapeGlyph(id: id, color: on ? .white : .primary)
                        .padding(8)
                        .frame(width: 50, height: 40)
                        .background(RoundedRectangle(cornerRadius: 5).fill(on ? BarTheme.logicBlue : (hovered == id ? Color.primary.opacity(0.12) : Color.primary.opacity(0.05))))
                        .contentShape(Rectangle())
                        .onHover { inside in if inside { hovered = id } else if hovered == id { hovered = nil } }
                        .onTapGesture { choose(id) }
                        .tip(name(id) + (shapes.firstIndex(of: id).flatMap { $0 < 8 ? "  (key \($0 + 1))" : nil } ?? ""))
                }
            }
            Text(name(hovered ?? current)).font(.system(size: 12, weight: hovered == nil ? .semibold : .regular))
        }
        .padding(12)
    }

    private func choose(_ id: Int) {
        document.pickShape(id)
        open = false
    }
}

/// A shape's curve, as on the inspector's tiles, drawn in `color`.
struct ShapeGlyph: View {
    let id: Int
    var color: Color = .primary
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            let n = 32
            for i in 0...n {
                let x = Double(i) / Double(n)
                let y = ShapeTile.sample(id: id, x: x)
                let p = CGPoint(x: CGFloat(x) * size.width, y: size.height - CGFloat(y) * size.height)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Shows the first child whose ideal width fits, like ViewThatFits, but keeps every child
/// alive: the others are laid out at zero size far above the window, so their views keep
/// their identity (and their state) instead of being rebuilt on each layout pass.
struct FirstFit: Layout {
    struct Cache { var chosen = 0 }
    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func choose(_ width: CGFloat?, _ subviews: Subviews) -> Int {
        guard let width else { return 0 }
        for (i, v) in subviews.enumerated() where v.sizeThatFits(.unspecified).width <= width { return i }
        return max(subviews.count - 1, 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        cache.chosen = choose(proposal.width, subviews)
        let size = subviews[cache.chosen].sizeThatFits(proposal)
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let chosen = choose(bounds.width, subviews)
        for (i, v) in subviews.enumerated() {
            if i == chosen {
                v.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            } else {
                v.place(at: CGPoint(x: bounds.minX, y: bounds.minY - 10_000), proposal: .zero)
            }
        }
    }
}

// MARK: - Pieces

/// A drop-down in the bar: its label and a small chevron, on the bar's control shape.
struct BarMenu<Content: View, Label: View>: View {
    let theme: BarTheme
    var minWidth: CGFloat? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let _ = PerfBodies.hit("BarMenu")
        Menu {
            content()
        } label: {
            HStack(spacing: 5) {
                label().lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(theme.secondary)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: minWidth, minHeight: theme.controlHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.corner).fill(hovering && enabled ? theme.controlHover : theme.control))
            .overlay(RoundedRectangle(cornerRadius: theme.corner).stroke(theme.border, lineWidth: 1))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.45)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
    }
}

/// A button or toggle in the bar; `on` fills it (Logic's blue, or the web's selected tile).
struct BarButton<Label: View>: View {
    let theme: BarTheme
    let on: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let _ = PerfBodies.hit("BarButton")
        Button(action: action) {
            label()
                .font(theme.font(12, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Color.white : theme.text)
                .padding(.horizontal, 8)
                .frame(minWidth: theme.controlHeight, minHeight: theme.controlHeight)
                .background(RoundedRectangle(cornerRadius: theme.corner)
                    .fill(on ? theme.active : (hovering && enabled ? theme.controlHover : theme.control)))
                .overlay(RoundedRectangle(cornerRadius: theme.corner).stroke(on ? theme.activeBorder : theme.border, lineWidth: 1))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
    }
}

/// A bar drop-down whose menu is built when it is clicked, as an AppKit menu: nothing is
/// built while the bar redraws (it redraws on every drag frame).
struct BarPopUp<Label: View>: View {
    let theme: BarTheme
    let items: () -> [ContextMenuItem]
    @ViewBuilder let label: () -> Label
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let _ = PerfBodies.hit("BarPopUp")
        Button(action: pop) {
            HStack(spacing: 5) {
                label().lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(theme.secondary)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: theme.controlHeight, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.corner).fill(hovering && enabled ? theme.controlHover : theme.control))
            .overlay(RoundedRectangle(cornerRadius: theme.corner).stroke(theme.border, lineWidth: 1))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
    }

    private func pop() {
        guard let event = NSApp.currentEvent, let window = event.window ?? NSApp.keyWindow,
              let content = window.contentView else { return }
        let menu = MenuBridge.menu(items())
        let p = content.convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: NSPoint(x: p.x - 8, y: content.isFlipped ? p.y + 14 : p.y - 14), in: content)
    }
}

/// ContextMenuItem → NSMenu (submenus, checks, separators, disabled items).
enum MenuBridge {
    final class Target: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func fire() { action() }
    }

    @MainActor static func menu(_ items: [ContextMenuItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if item.isSeparator { menu.addItem(.separator()); continue }
            let mi = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            if let children = item.children {
                mi.submenu = Self.menu(children)
            } else {
                let target = Target(item.action)
                mi.target = target
                mi.action = #selector(Target.fire)
                mi.representedObject = target   // keeps the target alive with the item
            }
            mi.isEnabled = item.isEnabled
            mi.state = item.isChecked ? .on : .off
            menu.addItem(mi)
        }
        return menu
    }
}
