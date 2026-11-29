import SwiftUI
import IDTAPCore
import IDTAPCanvas

/// Band 1 of the Logic-inspired layout: the control bar across the top of the editor.
///
///     [Mix][Display][Tuning][Labels][Meter][Stack][…]   ⏪ ⏩ ■ ▶ 🔁
///     ┌ 0:12.3 │ 3 · 5 │ 120 │ Yaman ┐   🎵 metronome  ━━ volume   Save
///     └ TIME   CYCLE·BEAT TEMPO  Sa 240 ┘
///     (a thin position line under the display; click it to jump)
struct ControlBar: View {
    @Bindable var document: DocumentSession
    @Binding var controlsMode: String
    @Binding var controlsShown: Bool
    private let theme = BarTheme.current
    @Environment(\.openWindow) private var openWindow
    @State private var metronomeOpen = false

    /// IDTAP_OPEN_POPOVER=sa|speed|metronome (Debug snapshots): open that drop-down shortly
    /// after the window appears, so a snapshot can show it.
    static func snapshotOpens(_ name: String) async -> Bool {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["IDTAP_OPEN_POPOVER"] == name else { return false }
        try? await Task.sleep(for: .seconds(1.5))
        return true
        #else
        return false
        #endif
    }

    /// (panel mode, SF Symbol, name): the bottom panels, as the player's icons were.
    static let panels: [(String, String, String)] = [
        ("Synthesis", "slider.vertical.3", "Mix"),
        ("Display", "eye", "Display"),
        ("Tuning", "tuningfork", "Tuning"),
        ("Tag", "tag", "Labels"),
        ("Meter", "metronome", "Meter"),
        ("Assemblage", "square.stack.3d.up", "Assemblages"),
    ]
    static let morePanels: [(String, String)] = [("Analyze", "Analyzer…"), ("Share", "Share"), ("Download", "Download")]

    var body: some View {
        let _ = PerfBodies.hit("ControlBar")
        HStack(spacing: 10) {
            viewButtons
            Spacer(minLength: 8)
            transport
            LCDDisplay(document: document)
            rightGroup
            Spacer(minLength: 8)
            saveButton
        }
        .padding(.horizontal, 10)
        .frame(height: 58)
        .background(WebTheme.controlBar)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.divider).frame(height: 1) }
        .foregroundStyle(theme.text)
        .font(theme.font())
    }

    // MARK: View buttons (Logic's Library / Inspector / Mixer)

    private func togglePanel(_ mode: String) {
        // Analyze is its own window now (#20), following the transcription in front.
        if mode == "Analyze" {
            #if os(macOS)
            openWindow(id: "analyzer")
            #endif
            return
        }
        if controlsShown && controlsMode == mode { controlsShown = false }
        else { controlsMode = mode; controlsShown = true }
    }

    private var viewButtons: some View {
        HStack(spacing: 3) {
            ForEach(Self.panels, id: \.0) { mode, symbol, name in
                BarButton(theme: theme, on: controlsShown && controlsMode == mode, action: { togglePanel(mode) }) {
                    Image(systemName: symbol).font(.system(size: 13))
                }
                .tip("\(name) panel (click again to close)")
            }
            BarPopUp(theme: theme, items: {
                Self.morePanels.map { mode, name in
                    ContextMenuItem(name, isChecked: controlsShown && controlsMode == mode) { [self] in togglePanel(mode) }
                }
            }) { Image(systemName: "ellipsis").font(.system(size: 12)) }
            .tip("More: Analyzer, Share, Download")
        }
    }

    // MARK: Transport

    private var transport: some View {
        HStack(spacing: 3) {
            BarButton(theme: theme, on: false, action: { document.nudge(by: -15) }) {
                Image(systemName: "backward.fill").font(.system(size: 13))
            }.tip("Back 15 s (⌘←)")
            BarButton(theme: theme, on: false, action: { document.nudge(by: 15) }) {
                Image(systemName: "forward.fill").font(.system(size: 13))
            }.tip("Forward 15 s (⌘→)")
            BarButton(theme: theme, on: false, action: {
                // Logic's stop: stop; pressed again (or when stopped), back to the start.
                if document.isPlaying { document.togglePlay() } else { document.seek(to: 0) }
            }) {
                Image(systemName: "stop.fill").font(.system(size: 13))
            }.tip("Stop; press again to go back to the start")
            BarButton(theme: theme, on: document.isPlaying, action: { document.togglePlay() }) {
                Image(systemName: document.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 14))
            }.tip("Play / pause (Space)")
            BarButton(theme: theme, on: document.loopEnabled, action: { toggleLoop() }) {
                Image(systemName: "repeat").font(.system(size: 13, weight: .semibold))
            }.tip(document.loopEnd > document.loopStart
                   ? String(format: "Loop %.2f–%.2f s; play starts at its start (drag along the ruler to change it)", document.loopStart, document.loopEnd)
                   : "Loop: drag along the ruler to choose what repeats (or right-click the ruler ▸ Loop Phrase)")
        }
        .disabled(!document.isReady)
    }

    /// Loop on with no region yet: loop the visible part of the timeline.
    private func toggleLoop() {
        if !document.loopEnabled, document.loopEnd <= document.loopStart {
            document.loopStart = document.viewport.timeStart
            document.loopEnd = document.viewport.timeEnd
        }
        document.loopEnabled.toggle()
    }

    // MARK: Right: metronome, volume

    private var rightGroup: some View {
        HStack(spacing: 8) {
            BarButton(theme: theme, on: document.metronomeEnabled, action: { metronomeOpen = true }) {
                Image(systemName: "metronome").font(.system(size: 13))
            }
            .task { if await Self.snapshotOpens("metronome") { metronomeOpen = true } }
            .popover(isPresented: $metronomeOpen, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Metronome", isOn: $document.metronomeEnabled).toggleStyle(.switch).controlSize(.small)
                        .font(.system(size: 12, weight: .semibold))
                    DropSlider(title: "Volume", value: Binding(get: { Double(document.metronomeGain) }, set: { document.metronomeGain = Float($0) }),
                               range: 0...1, readout: String(format: "%.0f%%", document.metronomeGain * 100), lockedWhilePlaying: false)
                        .disabled(!document.metronomeEnabled)
                    if document.pieceInfo.meterCount == 0 {
                        Text("This piece has no meter yet, so the metronome has no beats to play.").font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(width: 230)
            }
            .tip("Metronome: clicks on the meter's pulses. Click for on/off and its volume")
            HStack(spacing: 4) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(theme.secondary)
                Slider(value: Binding(get: { Double(document.masterGain) }, set: { document.masterGain = Float($0) }), in: 0...1)
                    .frame(width: 80)
                    .controlSize(.mini)
                    .tint(BarTheme.logicBlue)
            }
            .tip("Master volume")
        }
    }

    private var saveButton: some View {
        BarButton(theme: theme, on: false, action: { Task { await document.save() } }) {
            HStack(spacing: 5) {
                if document.isDirty { Circle().fill(Color(red: 0.95, green: 0.6, blue: 0.2)).frame(width: 7, height: 7) }
                Text("Save")
            }
        }
        .disabled(!document.canSave || !document.isDirty)
        .tip(!document.canSave ? "This piece can't be saved (it isn't yours, or it is the demo)"
              : document.isDirty ? "Save (⌘S)" : "Saved")
    }
}

/// Logic's LCD: the position (and cycle · beat inside a meter), tempo, raga and Sa, and speed,
/// over a thin position line. Click the time to type one to jump to; click Sa to change it;
/// click the speed for a menu.
struct LCDDisplay: View {
    @Bindable var document: DocumentSession
    @State private var editingTime = false
    @State private var timeText = ""
    @State private var editingSa = false
    @State private var editingSpeed = false

    private static var lcd: Color { WebTheme.g(0.07, 0.97) }
    private static var digit: Color { WebTheme.g(0.93, 0.08) }
    private static var caption: Color { WebTheme.g(0.55, 0.45) }

    var body: some View {
        let _ = PerfBodies.hit("LCDDisplay")
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                field(width: 104, caption: "TIME") {
                    Text(Self.timeString(document.playheadTime))
                        .font(.system(size: 20, weight: .medium, design: .monospaced))
                }
                .onTapGesture { timeText = Self.timeString(document.playheadTime); editingTime = true }
                .popover(isPresented: $editingTime, arrowEdge: .bottom) { timeEditor }
                .tip("Position. Click to type a time to jump to (m:ss.s)")
                separator
                field(width: 66, caption: "CYCLE · BEAT") {
                    Text(cycleBeat ?? "–").font(.system(size: 15, weight: .medium, design: .monospaced))
                }
                .tip("Where the playhead is in the meter (cycle · beat), when a meter is under it")
                separator
                field(width: 52, caption: "TEMPO") {
                    Text(tempo.map { String(format: "%.0f", $0) } ?? "–").font(.system(size: 15, weight: .medium, design: .monospaced))
                }
                .tip("The meter's tempo (beats per minute) at the playhead")
                separator
                field(width: 112, caption: saCaption) {
                    HStack(spacing: 4) {
                        Text(document.pieceInfo.ragaName ?? document.summary.ragaName ?? "–")
                            .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if document.transpositionCents != 0 {
                            Text(String(format: "%+.0f¢", document.transpositionCents))
                                .font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(BarTheme.logicBlue)
                        }
                    }
                }
                .onTapGesture { editingSa = true }
                .popover(isPresented: $editingSa, arrowEdge: .bottom) { pitchEditor }
                .task { if await ControlBar.snapshotOpens("sa") { editingSa = true } }
                .tip("\(pitchNames.set) and \(pitchNames.tonic). Click to shift the pitch\(document.barEditable ? " or change \(pitchNames.tonic)" : "")")
                separator
                field(width: 52, caption: "SPEED") {
                    Text(String(format: "%.2f×", document.speed)).font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(document.speed == 1 ? Self.digit : BarTheme.logicBlue)
                }
                .onTapGesture { editingSpeed = true }
                .popover(isPresented: $editingSpeed, arrowEdge: .bottom) { speedEditor }
                .task { if await ControlBar.snapshotOpens("speed") { editingSpeed = true } }
                .tip("Playback speed (the pitch stays). Click to change it")
            }
            .frame(height: 40)
            progressLine
        }
        .foregroundStyle(Self.digit)
        .background(RoundedRectangle(cornerRadius: 7).fill(Self.lcd))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(WebTheme.g(0.25, 0.70), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }

    private var separator: some View { Rectangle().fill(WebTheme.g(0.2, 0.84)).frame(width: 1, height: 28) }

    private func field<C: View>(width: CGFloat, caption: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 1) {
            content()
            Text(caption).font(.system(size: 8, weight: .semibold)).foregroundStyle(Self.caption).lineLimit(1)
        }
        .frame(width: width)
        .contentShape(Rectangle())
    }

    /// The thin line under the display: how far through the piece (Logic's blue bar).
    private var progressLine: some View {
        GeometryReader { geo in
            let dur = max(document.pieceInfo.duration ?? 1, 0.001)
            let frac = min(max(document.playheadTime / dur, 0), 1)
            ZStack(alignment: .leading) {
                WebTheme.g(0.16, 0.86)
                Rectangle().fill(BarTheme.logicBlue).frame(width: max(2, geo.size.width * frac))
            }
            .contentShape(Rectangle())
            .onTapGesture { p in document.seek(to: p.x / max(geo.size.width, 1) * dur) }
        }
        .frame(height: 4)
        .tip("How far through the piece; click to jump")
    }

    // MARK: Values

    private var saCaption: String {
        guard let sa = document.pieceInfo.fundamental, sa > 0 else { return pitchNames.set.uppercased() }
        return String(format: "%@ %.0f Hz", pitchNames.tonic, sa).uppercased()
    }

    /// The piece's tradition's names for the raga and Sa ("Scale" and "Tonic" for Cantonese).
    private var pitchNames: (set: String, tonic: String) {
        let t = document.piece?.model?.tradition ?? .hindustani
        return (t.pitchSetLabel, t.tonicLabel)
    }

    private var tempo: Double? { document.meter(at: document.playheadTime)?.tempo }

    /// Cycle · beat of the meter under the playhead: its top-layer pulses, counted from its start.
    private var cycleBeat: String? {
        let t = document.playheadTime
        guard let m = document.meter(at: t) else { return nil }
        let beats = m.allPulses.filter { ($0.lowestLayer ?? 0) == 0 }.map(\.realTime).sorted()
        guard let idx = beats.lastIndex(where: { $0 <= t + 1e-6 }) else { return nil }
        let perCycle = max(1, m.hierarchy.first?.total ?? beats.count)
        return "\(idx / perCycle + 1) · \(idx % perCycle + 1)"
    }

    static func timeString(_ t: Double) -> String {
        let m = Int(t) / 60, s = Int(t) % 60, ds = Int((t - floor(t)) * 10)
        return String(format: "%d:%02d.%d", m, s, ds)
    }

    /// "1:23.4", "83.4", "1:23" → seconds.
    static func parseTime(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        switch parts.count {
        case 1: return Double(parts[0])
        case 2: guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }; return m * 60 + s
        case 3: guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }; return h * 3600 + m * 60 + s
        default: return nil
        }
    }

    // MARK: Editors

    private var timeEditor: some View {
        HStack {
            Text("Go to")
            TextField("m:ss.s", text: $timeText)
                .frame(width: 90)
                .onSubmit {
                    if let t = Self.parseTime(timeText) { document.seek(to: min(max(0, t), document.pieceInfo.duration ?? t)) }
                    editingTime = false
                }
        }
        .padding(10)
    }

    /// Click Sa: a pitch-shift slider (the recording and the synthesis together) and, on an
    /// editable piece, Sa's frequency.
    private var pitchEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            DropSlider(title: "Pitch shift", value: $document.transpositionCents, range: -200...200,
                       readout: String(format: "%+.0f¢", document.transpositionCents), reset: 0,
                       isPlaying: document.isPlaying)
            if document.barEditable {
                Divider()
                HStack(spacing: 8) {
                    Text(pitchNames.tonic)
                    NumberField(value: document.pieceInfo.fundamental ?? 220, range: 60...1000, step: 1, format: "%.2f") { document.setSaFrequency($0) }
                        .frame(width: 80)
                    Text("Hz").foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(width: 250)
    }

    /// Click the speed: half to double speed on a slider, the pitch kept.
    private var speedEditor: some View {
        DropSlider(title: "Speed", value: Binding(get: { log2(document.speed) }, set: { document.speed = pow(2, $0) }), range: -1...1,
                   readout: String(format: "%.2f×", document.speed), reset: 0, isPlaying: document.isPlaying,
                   ends: ("0.5×", "2×"))
            .padding(12)
            .frame(width: 250)
    }
}

/// A drop-down slider (the LCD's pitch and speed, the metronome's volume): a title and readout,
/// the slider, and a Reset button. Pitch and speed can't change while playing.
struct DropSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var readout: String
    var reset: Double? = nil
    var isPlaying = false
    var lockedWhilePlaying = true
    var ends: (String, String)? = nil

    var body: some View {
        let locked = isPlaying && lockedWhilePlaying
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(readout).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                if let reset {
                    Button("Reset") { value = reset }.controlSize(.small).disabled(value == reset || locked)
                }
            }
            Slider(value: $value, in: range).controlSize(.small).disabled(locked)
            if let ends {
                HStack { Text(ends.0); Spacer(); Text(ends.1) }.font(.system(size: 9.5)).foregroundStyle(.secondary)
            }
            if locked { Text("Stop playback to change it.").font(.system(size: 10.5)).foregroundStyle(.secondary) }
        }
    }
}
