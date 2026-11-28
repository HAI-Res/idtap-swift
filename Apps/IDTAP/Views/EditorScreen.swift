import SwiftUI
import IDTAPCanvas
import IDTAPCore

/// The editor: an upper row with the renderer on the left and the 240-pt control box on the
/// right; the 200-pt controls panel above the 100-pt player bar at the bottom. Navigation
/// (library, web app, account) lives in the Mac menu bar, and the window title names the piece,
/// so there is no in-window nav strip.
struct EditorScreen: View {
    @Bindable var document: DocumentSession
    @AppStorage("studio.swara.idtap.controlsMode") private var controlsMode = "Synthesis"
    /// The bottom panel starts closed each time a piece opens; a player-bar icon opens it.
    @State private var controlsShown = false
    @Environment(AppModel.self) private var app
    @State private var newTrackTitle = ""
    @AppStorage(BarAppearance.storageKey) private var appearance = BarAppearance.defaultValue

    @AppStorage(ChromeMode.storageKey) private var chromeMode = ChromeMode.defaultValue
    /// The window's own scheme (the Mac's Appearance), read outside the override below so
    /// Match System follows it.
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        let _ = PerfBodies.hit("EditorScreen")
        // Keyed on the look and mode: WebTheme's colours are read when views are built, so a
        // change rebuilds the editor's chrome (the timeline keeps its state in the document).
        _ = (appearance, chromeMode)
        // Match System: the Mac's appearance is cached; a change of scheme refreshes it.
        if (systemScheme == .light) != SettingsCache.shared.systemIsLight { SettingsCache.shared.refresh() }
        return content
            .environment(\.colorScheme, WebTheme.isMac ? WebTheme.colorScheme : .dark)
            .id("\(BarAppearance.current.rawValue)-\(WebTheme.isLight)")
    }

    private var isMac: Bool { _ = appearance; return BarAppearance.current == .mac }

    private var content: some View {
        VStack(spacing: 0) {
            // Mac look: Logic's control bar at the top (transport, position display, panels)
            // instead of the web's player at the bottom.
            if isMac {
                ControlBar(document: document, controlsMode: $controlsMode, controlsShown: $controlsShown)
            }
            rendererArea
                .frame(maxHeight: .infinity)
            if controlsShown {
                ControlsPanelView(document: document, mode: controlsMode, onClose: { controlsShown = false })
                    .frame(height: controlsMode == "Synthesis" ? WebTheme.mixerHeight : WebTheme.controlsHeight)
            }
            #if DEBUG
            Color.clear.frame(height: 0).onAppear {
                // IDTAP_PANEL=<mode> (Display, Synthesis, Tuning, Meter…): open that panel, for snapshots.
                if let mode = ProcessInfo.processInfo.environment["IDTAP_PANEL"] { controlsMode = mode; controlsShown = true }
            }
            #endif
            if !isMac {
                PlayerBar(document: document, controlsMode: $controlsMode, controlsShown: $controlsShown)
                    .frame(height: WebTheme.playerHeight)
            }
        }
        .background(WebTheme.black)
        .font(WebTheme.font())
        .sheet(isPresented: $document.showHistory) { EditHistoryView(document: document) }
        .sheet(isPresented: $document.showKeysReference) { KeysReferenceSheet() }
        #if os(macOS)
        .sheet(isPresented: $document.showVoice) { VoiceSheet(document: document) }
        #endif
        #if os(macOS)
        .sheet(isPresented: $document.showModelTrack) { ModelTrackSheet(document: document) }
        #endif
        .alert("Add Empty Track", isPresented: $document.showAddTrack) {
            TextField("Title", text: $newTrackTitle)
            Button("Add") { document.addEmptyTrack(title: newTrackTitle.trimmingCharacters(in: .whitespaces)) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("A new track to transcribe by hand. Leave the title empty to show the instrument.") }
        .alert("Delete track \(document.trackLabel(document.editingTrack))?", isPresented: $document.showDeleteTrack) {
            Button("Delete", role: .destructive) { document.deleteTrack(document.editingTrack) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Its trajectories go with it. Edit ▸ Undo brings it back.") }
        .onChange(of: document.showAddTrack) { _, shown in
            if shown { newTrackTitle = app.user?.name ?? NSFullUserName() }
        }
        .sheet(isPresented: $document.showInfo) { TranscriptionInfoSheet(document: document) }
        .sheet(isPresented: $document.showTradition) { TraditionSheet(document: document) }
        // The transcription's labels (#18): its title, then raga · singer · location.
        .navigationTitle(document.displayTitle)
        #if os(macOS)
        .navigationSubtitle(document.subtitle(currentUserID: app.user?.uid))
        #endif
    }

    /// Renderer.vue: the mode-tile row, then the plot with the x axis on top and the y axis on
    /// the left, zoom corner boxes, and the overview strip standing in for the scrollbar.
    private var rendererArea: some View {
        VStack(spacing: 0) {
            // The editor bar (Logic's "Region:" row): selection, Edit / Functions / View, tools,
            // Snap, Drag and zoom. ModeRow (the web's tile row) keeps the tool list.
            EditorBar(document: document).equatable()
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

/// The edit-mode row: labelled tiles (icon + name) instead of the web's bare initials, so a
/// mode can be found without hovering. ⌘1…⌘5 choose them from the Mode menu.
struct ModeRow: View {
    @Bindable var document: DocumentSession

    struct ModeInfo {
        let mode: DocumentSession.EditMode
        let name: String
        let symbol: String
        let help: String
    }

    static let modes: [ModeInfo] = [
        ModeInfo(mode: .select, name: "Select", symbol: "cursorarrow", help: "Select trajectories, drag their points, right-click for menus"),
        ModeInfo(mode: .draw, name: "Draw", symbol: "pencil", help: "Click a series of points; ⏎ commits them as a trajectory"),
        ModeInfo(mode: .phraseDivisions, name: "Phrases", symbol: "rectangle.split.3x1", help: "A dashed line follows the pointer: click to start a new phrase there (on the plot or in the phrase row). Click a division to remove it. Any time: right-click the ruler"),
        ModeInfo(mode: .meter, name: "Meter", symbol: "metronome", help: "Drag meter pulses"),
        ModeInfo(mode: .chikaris, name: "Chikari", symbol: "xmark", help: "Click to add a chikari stroke; click one to remove it"),
    ]

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(Array(Self.modes.enumerated()), id: \.offset) { i, info in
                    LabeledTile(title: info.name, symbol: info.symbol, selected: document.editMode == info.mode)
                        .onTapGesture { document.editMode = info.mode }
                        .tip("\(info.help)  (⌘\(i + 1))")
                }
            }
            if let tracks = document.piece?.tracks, tracks.count > 1 {
                Text("Instrument").font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
                HStack(spacing: 0) {
                    ForEach(tracks) { t in
                        LabeledTile(title: "\(t.id + 1) · \(t.name)", symbol: nil, selected: document.editingTrack == t.id)
                            .onTapGesture { document.editingTrack = t.id }
                            .tip("Edit track \(t.id + 1): \(t.name)")
                    }
                }
            }
            if document.piece?.tracks.first(where: { $0.id == document.editingTrack })?.hasSecondString == true {
                Text("String").font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText)
                HStack(spacing: 0) {
                    ForEach([(0, "Main"), (1, "Second")], id: \.0) { idx, name in
                        LabeledTile(title: name, symbol: nil, selected: document.editingString == idx)
                            .onTapGesture { document.editingString = idx }
                            .tip("Draw and paste on the \(name.lowercased()) string")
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
            // What the plot's legend box used to show (the mode is the selected tile already).
            if !document.selection.isEmpty {
                Text("\(document.selection.count) selected" + (document.selectedDot.map { " · point \($0 + 1)" } ?? ""))
                    .font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText).lineLimit(1)
            }
            if let r = document.loopRegion {
                Text(String(format: "Loop %.2f–%.2f s", r.0, r.1))
                    .font(WebTheme.font(11)).foregroundStyle(WebTheme.secondaryText).lineLimit(1)
            }
            if document.isDirty {
                HStack(spacing: 4) {
                    Circle().fill(Color(red: 0.95, green: 0.6, blue: 0.2)).frame(width: 6, height: 6)
                    Text("Unsaved").font(WebTheme.font(11)).foregroundStyle(WebTheme.text)
                }
                .tip("This piece has edits that are not on swara.studio yet (⌘S saves)")
            }
        }
        .padding(.horizontal, 4)
    }
}

/// A mode-row tile: optional SF Symbol and a name, lightgrey border, #404d43 when selected.
struct LabeledTile: View {
    let title: String
    let symbol: String?
    let selected: Bool

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .medium)) }
            Text(title).font(WebTheme.font(12, weight: selected ? .semibold : .regular)).lineLimit(1)
        }
        .foregroundStyle(selected ? Color.white : Color(white: 0.8))
        .padding(.horizontal, 10)
        .frame(height: WebTheme.modeTileSize)
        .background(selected ? WebTheme.tileSelected : WebTheme.panel)
        .overlay(Rectangle().stroke(Color(white: selected ? 0.9 : 0.55), lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// The 200-pt panel above the player, showing whichever controls the player-bar icon selected
/// (EditorAudioPlayer's ControlsMode).
struct ControlsPanelView: View {
    @Bindable var document: DocumentSession
    var mode: String
    var onClose: () -> Void = {}

    /// Panels still laid out as a column (labels, assemblages, analyzer) scroll down; the
    /// others are cards that scroll sideways on their own.
    private static let columnModes: Set<String> = ["Tag", "Assemblage", "Analyze"]

    var body: some View {
        Group {
            if Self.columnModes.contains(mode) {
                ScrollView { panel.padding(10).frame(maxWidth: .infinity, alignment: .leading) }
            } else {
                panel
            }
        }
        .background(WebTheme.panel)
        .foregroundStyle(WebTheme.text)
        .tint(WebTheme.isLight ? Color.accentColor : Color(white: 0.85))
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WebTheme.secondaryText)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Close this panel (or click its icon again)")
            .padding(4)
        }
        .overlay(alignment: .top) { Rectangle().fill(WebTheme.hairline).frame(height: 1) }
    }

    @ViewBuilder private var panel: some View {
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
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DownloadPanel: View {
    @Bindable var document: DocumentSession
    var body: some View {
        PanelCards {
            PanelCard(title: "Download", symbol: "arrow.down.circle", width: 360) {
                PanelNote("JSON and Excel exports come from the server; use the web app's Download panel for now. An offline synthesis render of this piece is available from the Mix panel.")
            }
        }
    }
}

struct SharePanel: View {
    @Bindable var document: DocumentSession
    var body: some View {
        let link = "https://swara.studio/editor?id=\(document.summary.id)&t=\(Int(document.playheadTime))"
        PanelCards {
            PanelCard(title: "Share this moment", symbol: "square.and.arrow.up", width: 460) {
                Text(link).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 5).fill(WebTheme.panel))
                HStack {
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link, forType: .string)
                    }
                    .controlSize(.small)
                    Spacer()
                }
                PanelNote("Opens this transcription in the web editor at the playhead (\(Int(document.playheadTime)) s).")
            }
        }
    }
}

/// The tuning part of the web's tuning-fork panel: Sa frequency, cents per degree, drone levels.
struct TuningPanel: View {
    @Bindable var document: DocumentSession

    var body: some View {
        PanelCards {
            PanelCard(title: "Sa", symbol: "tuningfork", width: 200) {
                PanelRow(label: "Frequency") {
                    TextField("Hz", value: Binding(get: { document.piece?.fundamental ?? 0 }, set: { document.setSaFrequency($0) }),
                              format: .number.precision(.fractionLength(2)))
                        .multilineTextAlignment(.trailing).frame(width: 70)
                        .disabled(!document.isEditable)
                    Text("Hz").foregroundStyle(WebTheme.secondaryText)
                }
                Button("Reset tuning") { document.resetTunings() }
                    .controlSize(.small)
                    .disabled(!document.isEditable)
                PanelNote(document.isEditable
                          ? "Sa and each note's cents are part of the transcription (⌘Z undoes them)."
                          : "This transcription is read-only; the drones still play.")
            }
            // One column per note, all visible at once (#24): name and Hz above, the drone's
            // level as a vertical slider, the cents beneath. PanelCards scrolls sideways if a
            // tuning has more notes than the window is wide.
            if let tones = document.piece?.score.tuningTones, !tones.isEmpty {
                let names = noteNames(count: tones.count)
                PanelCard(title: "Notes and drones", symbol: "music.note.list",
                          width: max(200, CGFloat(tones.count) * (Self.columnWidth + Self.columnSpacing) + 24 - Self.columnSpacing)) {
                    HStack(alignment: .top, spacing: Self.columnSpacing) {
                        ForEach(Array(tones.enumerated()), id: \.offset) { i, tone in
                            noteColumn(i, name: names[safe: i] ?? tone.label, hz: tone.frequency)
                        }
                    }
                }
            } else {
                PanelCard(title: "Notes and drones", symbol: "music.note.list", width: 200) {
                    PanelNote("No notes to tune yet.")
                }
            }
        }
    }

    static let columnWidth: CGFloat = 52
    static let columnSpacing: CGFloat = 6

    private func noteColumn(_ i: Int, name: String, hz: Double) -> some View {
        VStack(spacing: 3) {
            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(String(format: "%.1f", hz)).font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(WebTheme.secondaryText).lineLimit(1)
            VerticalNSSlider(value: Binding(get: { Double(document.tuningGains[safe: i] ?? 0) },
                                            set: { document.setTuningGain(i, Float($0)) }), range: 0...1)
                .frame(width: 24, height: 74)
                .tip("Drone level for \(name)")
            HStack(spacing: 1) {
                TextField("¢", value: Binding(get: { document.centsDeviation(at: i).rounded() },
                                              set: { document.setCentsDeviation(at: i, min(100, max(-100, $0.rounded()))) }),
                          format: .number.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
                    .font(.system(size: 10.5, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder).controlSize(.mini)
                    .frame(width: 36)
                    .tip("Cents from equal temperament for \(name), -100 to +100")
                Stepper("", value: Binding(get: { document.centsDeviation(at: i) }, set: { document.setCentsDeviation(at: i, $0) }),
                        in: -100...100, step: 1)
                    .labelsHidden().controlSize(.mini)
            }
            .disabled(!document.isEditable)
        }
        .frame(width: Self.columnWidth)
    }

    /// The raga's notes from Sa up, named in Display ▸ Pitch Names, when they match the tones.
    private func noteNames(count: Int) -> [String] {
        guard let sa = document.piece?.fundamental, let raga = document.piece?.model?.raga else { return [] }
        let pitches = raga.getPitches(low: sa * 0.999, high: sa * 1.999)
        guard pitches.count == count else { return [] }
        return pitches.map { document.pitchNotation.name($0) }
    }
}
