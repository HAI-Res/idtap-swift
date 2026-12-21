import SwiftUI
import Combine
import IDTAPCanvas
import IDTAPScore

// The Mix panel as a mixing console (Logic's mixer): one channel strip per track, one for the
// recording, and the output. Top to bottom a strip has its icon and Show switch, the sitar's
// second string and chikari levels, a pan knob, its level and peak in dB, the fader beside a
// level meter, Mute and Solo, and its name in its colour.

/// Fader and meter scale: dB to a 0…1 position, piecewise linear like a console's (most of the
/// travel near unity; the bottom is −∞).
enum FaderScale {
    static let maxDB: Double = 6
    private static let points: [(db: Double, pos: Double)] = [(-60, 0.03), (-40, 0.15), (-24, 0.32), (-12, 0.52), (-6, 0.66), (0, 0.84), (6, 1)]

    static func position(db: Double) -> Double {
        guard db.isFinite, db > points[0].db else { return 0 }
        for i in 1..<points.count where db <= points[i].db {
            let a = points[i - 1], b = points[i]
            return a.pos + (db - a.db) / (b.db - a.db) * (b.pos - a.pos)
        }
        return 1
    }
    static func db(position p: Double) -> Double {
        guard p > points[0].pos else { return -.infinity }
        for i in 1..<points.count where p <= points[i].pos {
            let a = points[i - 1], b = points[i]
            return a.db + (p - a.pos) / (b.pos - a.pos) * (b.db - a.db)
        }
        return maxDB
    }
    static func db(gain: Float) -> Double { gain > 0 ? 20 * log10(Double(gain)) : -.infinity }
    static func gain(db: Double) -> Float { db.isFinite ? Float(pow(10, db / 20)) : 0 }
    static func text(_ db: Double) -> String {
        guard db.isFinite, db > -60 else { return "-∞" }
        return String(format: abs(db) < 0.05 ? "0.0" : "%.1f", db)
    }
    /// The gain `step` dB away (↑/↓, the scroll wheel). From −∞ a step up lands on −60 dB;
    /// below −60 dB a step down is −∞; the top is +6 dB.
    static func gain(stepping gain: Float, by step: Double) -> Float {
        let d = db(gain: gain)
        guard d.isFinite, d > -60 else { return step > 0 ? self.gain(db: -60) : 0 }
        let n = d + step
        return n < -60 ? 0 : self.gain(db: min(maxDB, n))
    }
    /// A typed level: "-6", "+3.5", "0", "-inf", "-∞" or "off". nil for anything else.
    static func gain(typed: String) -> Float? {
        let t = typed.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "db", with: "")
            .trimmingCharacters(in: .whitespaces)
        if ["-∞", "∞", "-inf", "inf", "off", "-infinity"].contains(t) { return 0 }
        guard let v = Double(t.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "−", with: "-")),
              v.isFinite else { return nil }
        return v <= -60 ? 0 : gain(db: min(maxDB, v))
    }
    /// The right-click menu's levels.
    static let presets: [Double] = [6, 0, -6, -12, -24, -.infinity]
}

/// The meters' state: levels polled from the engine 30 times a second with a console's fall,
/// and each channel's highest peak until clicked.
@Observable @MainActor
final class MixerMeters {
    var tracks: [Int: Float] = [:]
    var recording: Float = 0
    var output: Float = 0
    var peakTracks: [Int: Float] = [:]
    var peakRecording: Float = 0
    var peakOutput: Float = 0

    func poll(_ doc: DocumentSession) {
        let p = doc.takeMeterPeaks()
        let fall: Float = 0.82
        for (i, v) in p.tracks.enumerated() {
            tracks[i] = max(v, (tracks[i] ?? 0) * fall)
            peakTracks[i] = max(peakTracks[i] ?? 0, v)
        }
        recording = max(p.recording, recording * fall)
        peakRecording = max(peakRecording, p.recording)
        output = max(p.output, output * fall)
        peakOutput = max(peakOutput, p.output)
    }
}

struct MixPanel: View {
    @Bindable var document: DocumentSession
    @State private var meters = MixerMeters()
    private let tick = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 6) {
                ForEach(document.piece?.tracks ?? []) { track in trackStrip(track) }
                recordingStrip
                Rectangle().fill(PanelTheme.cardBorder).frame(width: 1).padding(.vertical, 4)
                outputStrip
                #if os(macOS)
                if document.matchTrack != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Match voice", isOn: $document.matchVoiceLevel)
                        Text(document.matchVoiceLevel ? document.voiceMatchSummary : "Manual levels")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Measure again") { document.measureVoiceLevel() }
                            .disabled(document.measuringVoice || !document.matchVoiceLevel)
                    }
                    .controlSize(.small)
                    .frame(width: 142, alignment: .leading)
                    .padding(8)
                    .help("Estimate the singer’s level from the recording. These trims apply before your faders. Measure again after major edits.")
                }
                #endif
            }
            .padding(10)
        }
        .scrollIndicators(.automatic)
        .onReceive(tick) { _ in meters.poll(document) }
    }

    private func float(_ get: @escaping () -> Float, _ set: @escaping (Float) -> Void) -> Binding<Double> {
        Binding(get: { Double(get()) }, set: { set(Float($0)) })
    }

    private func trackStrip(_ track: LoadedTrack) -> some View {
        let id = track.id
        return ChannelStrip(
            name: track.name, color: WebTheme.trackColor(id), symbol: symbol(for: track.instrument),
            gain: float({ document.trackGains[id] ?? 1 }, { document.setTrackGain(id, $0) }),
            pan: float({ document.trackPans[id] ?? 0 }, { document.setTrackPan(id, $0) }),
            muted: Binding(get: { document.mutedTracks.contains(id) },
                           set: { if $0 { document.mutedTracks.insert(id) } else { document.mutedTracks.remove(id) } }),
            soloed: Binding(get: { document.soloTracks.contains(id) },
                            set: { if $0 { document.soloTracks.insert(id) } else { document.soloTracks.remove(id) } }),
            silencedBySolo: document.anySolo && !document.soloTracks.contains(id),
            level: meters.tracks[id] ?? 0,
            peak: Binding(get: { meters.peakTracks[id] ?? 0 }, set: { meters.peakTracks[id] = $0 }),
            shown: Binding(get: { !document.hiddenTracks.contains(id) },
                           set: { if $0 { document.hiddenTracks.remove(id) } else { document.hiddenTracks.insert(id) } })
        ) {
            if track.hasSecondString {
                StripSend(label: "String 2", value: float({ document.secondStringGains[id] ?? 1 }, { document.setSecondStringGain(id, $0) }))
            }
            if track.hasChikari {
                StripSend(label: "Chikari", value: float({ document.chikariGains[id] ?? 1 }, { document.setChikariGain(id, $0) }))
            }
        }
    }

    private var recordingStrip: some View {
        ChannelStrip(
            name: "Recording", color: Color(white: 0.55), symbol: "waveform",
            gain: float({ document.recordingGain }, { document.recordingGain = $0 }),
            pan: float({ document.recordingPan }, { document.recordingPan = $0 }),
            muted: $document.recordingMuted, soloed: $document.recordingSoloed,
            silencedBySolo: document.anySolo && !document.recordingSoloed,
            level: meters.recording,
            peak: Binding(get: { meters.peakRecording }, set: { meters.peakRecording = $0 }),
            shown: nil
        ) {
            if !document.hasRecording {
                Text("No recording").font(.system(size: 9.5)).foregroundStyle(WebTheme.secondaryText)
            }
        }
        .opacity(document.hasRecording ? 1 : 0.55)
    }

    private var outputStrip: some View {
        ChannelStrip(
            name: "Output", color: BarTheme.logicBlue, symbol: "hifispeaker",
            gain: float({ document.masterGain }, { document.masterGain = $0 }),
            pan: nil, muted: nil, soloed: nil, silencedBySolo: false,
            level: meters.output,
            peak: Binding(get: { meters.peakOutput }, set: { meters.peakOutput = $0 }),
            shown: nil
        ) { EmptyView() }
    }

    private func symbol(for instrument: ScoreInstrument?) -> String {
        switch instrument {
        case .sitar?: return "guitars"
        case .sarangi?: return "music.quarternote.3"
        default: return "music.mic"
        }
    }
}

/// One channel strip.
struct ChannelStrip<Extra: View>: View {
    let name: String
    let color: Color
    let symbol: String
    @Binding var gain: Double
    var pan: Binding<Double>?
    var muted: Binding<Bool>?
    var soloed: Binding<Bool>?
    var silencedBySolo: Bool
    var level: Float
    @Binding var peak: Float
    var shown: Binding<Bool>?
    @ViewBuilder var extra: () -> Extra

    static var width: CGFloat { 92 }
    private var stripBG: Color { WebTheme.g(0.19, 0.93) }
    private var well: Color { WebTheme.g(0.11, 0.86) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
                Spacer(minLength: 0)
                if let shown {
                    Button { shown.wrappedValue.toggle() } label: {
                        Image(systemName: shown.wrappedValue ? "eye" : "eye.slash").font(.system(size: 10.5))
                            .foregroundStyle(shown.wrappedValue ? WebTheme.text : WebTheme.secondaryText)
                    }
                    .buttonStyle(.plain).tip(shown.wrappedValue ? "Shown on the plot; click to hide" : "Hidden from the plot; click to show")
                }
            }
            .frame(height: 14)
            VStack(spacing: 3) { extra() }.frame(minHeight: 30, alignment: .top)
            if let pan {
                PanKnob(value: pan).frame(height: 40)
            } else {
                Color.clear.frame(height: 40)
            }
            HStack(spacing: 3) {
                LevelField(gain: $gain, well: well)
                    .tip("Fader level (dB): click, type a level, Return")
                readout(peak > 0 ? FaderScale.text(FaderScale.db(gain: peak)) : "", warn: peak >= 1)
                    .onTapGesture { peak = 0 }
                    .tip("Highest peak (dB); click to clear")
            }
            HStack(alignment: .top, spacing: 4) {
                Fader(gain: $gain)
                LevelMeter(level: level)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 4) {
                if let muted {
                    stripButton("M", on: muted.wrappedValue, onColor: Color(red: 0.25, green: 0.62, blue: 0.95)) { muted.wrappedValue.toggle() }
                        .tip("Mute")
                }
                if let soloed {
                    stripButton("S", on: soloed.wrappedValue, onColor: Color(red: 0.98, green: 0.80, blue: 0.20)) { soloed.wrappedValue.toggle() }
                        .tip("Solo: while any channel is soloed, only soloed channels play")
                }
            }
            .frame(height: 20)
            Text(name)
                .font(.system(size: 10.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(color))
                .tip(name)
        }
        .padding(6)
        .frame(width: Self.width, height: WebTheme.mixerHeight - 20)
        .background(RoundedRectangle(cornerRadius: 7).fill(stripBG))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(PanelTheme.cardBorder, lineWidth: 1))
        .opacity(silencedBySolo || (muted?.wrappedValue ?? false) ? 0.62 : 1)
    }

    private func readout(_ text: String, warn: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(warn ? Color.red : WebTheme.text)
            .frame(maxWidth: .infinity).frame(height: 17)
            .background(RoundedRectangle(cornerRadius: 3).fill(well))
            .contentShape(Rectangle())
    }

    private func stripButton(_ label: String, on: Bool, onColor: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 11, weight: .bold))
                .foregroundStyle(on ? Color.black : WebTheme.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? onColor : WebTheme.g(0.27, 0.80)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A small level in a strip's slot area (the sitar's second string, the chikari).
struct StripSend: View {
    let label: String
    @Binding var value: Double

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(label)
                Spacer(minLength: 0)
                Text(String(format: "%.0f", value * 100)).foregroundStyle(WebTheme.secondaryText)
            }
            .font(.system(size: 9))
            Slider(value: $value, in: 0...1).controlSize(.mini)
        }
        .tip("\(label) level")
    }
}

/// A pan knob: drag up or down (or scroll), double-click for centre. Shows L64 … C … R63.
struct PanKnob: View {
    @Binding var value: Double
    @State private var dragStart: Double?

    var body: some View {
        VStack(spacing: 1) {
            ZStack {
                Circle().fill(WebTheme.g(0.10, 0.84))
                Circle().trim(from: 0.125, to: 0.875).stroke(WebTheme.g(0.32, 0.72), lineWidth: 2.5).rotationEffect(.degrees(90))
                // The arc from the centre to the value, as Logic shows it.
                Circle().trim(from: min(0.5, 0.5 + value * 0.375), to: max(0.5, 0.5 + value * 0.375))
                    .stroke(BarTheme.logicBlue, lineWidth: 2.5).rotationEffect(.degrees(90))
                Circle().fill(LinearGradient(colors: [WebTheme.g(0.45, 0.98), WebTheme.g(0.28, 0.82)], startPoint: .top, endPoint: .bottom))
                    .padding(5)
                Rectangle().fill(WebTheme.text).frame(width: 1.5, height: 7).offset(y: -7)
                    .rotationEffect(.degrees(value * 135))
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { g in
                    let start = dragStart ?? value
                    if dragStart == nil { dragStart = start }
                    value = min(1, max(-1, start - Double(g.translation.height) / 80))
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) { value = 0 }
            Text(label).font(.system(size: 9, design: .monospaced)).foregroundStyle(WebTheme.secondaryText)
        }
        .tip("Pan: drag up or down; double-click for centre")
    }

    private var label: String {
        let v = Int((value * 64).rounded())
        return v == 0 ? "C" : v < 0 ? "L\(-v)" : "R\(min(v, 63))"
    }
}

/// The fader: the system's own vertical slider (issue #41: the drawn fader's sliding cap was hard
/// on the eyes). A click anywhere on its track puts the level there at once, with nothing
/// travelling to get there; a drag continues from that point. Without dragging at all:
/// ↑ / ↓ step 1 dB (⇧ 0.1 dB) once it is clicked, the scroll wheel steps 1 dB, a right-click
/// offers common levels, double-click is 0 dB, and the readout above takes a typed level.
/// The slider holds the fader position (0…1 on `FaderScale`), so its travel keeps the console's
/// dB scale.
struct Fader: View {
    @Binding var gain: Double

    var body: some View {
        #if os(macOS)
        FaderSliderView(gain: $gain)
            .frame(width: 34)
            .tip("Level: click or drag; ↑/↓ or the scroll wheel for 1 dB steps; right-click for levels; double-click for 0 dB")
        #else
        Slider(value: Binding(get: { FaderScale.position(db: FaderScale.db(gain: Float(gain))) },
                              set: { gain = Double(FaderScale.gain(db: FaderScale.db(position: $0))) }), in: 0...1)
            .rotationEffect(.degrees(-90))
            .frame(width: 34)
        #endif
    }
}

/// The level readout above a fader, which also takes a typed level (Return applies, Esc leaves
/// it as it was).
struct LevelField: View {
    @Binding var gain: Double
    var well: Color
    @State private var text = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, f in if !f { editing = false } }
            } else {
                Text(FaderScale.text(FaderScale.db(gain: Float(gain))))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        text = FaderScale.text(FaderScale.db(gain: Float(gain)))
                        editing = true
                        focused = true
                    }
            }
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(WebTheme.text)
        .frame(maxWidth: .infinity).frame(height: 17)
        .background(RoundedRectangle(cornerRadius: 3).fill(well))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor, lineWidth: editing ? 1 : 0))
    }

    private func commit() {
        if let g = FaderScale.gain(typed: text) { gain = Double(g) }
        editing = false
    }
}

#if os(macOS)
import AppKit

/// NSSlider for a fader: holds the position on `FaderScale`, reports gain.
struct FaderSliderView: NSViewRepresentable {
    @Binding var gain: Double

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FaderSlider {
        let s = FaderSlider(value: position, minValue: 0, maxValue: 1,
                            target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        s.isVertical = true
        s.isContinuous = true
        s.controlSize = .regular
        s.setGain = { [weak coordinator = context.coordinator] g in coordinator?.set(g) }
        s.currentGain = { [weak coordinator = context.coordinator] in Float(coordinator?.parent.gain ?? 1) }
        return s
    }

    func updateNSView(_ s: FaderSlider, context: Context) {
        context.coordinator.parent = self
        if abs(s.doubleValue - position) > 1e-9 { s.doubleValue = position }
        s.isEnabled = context.environment.isEnabled
    }

    private var position: Double { FaderScale.position(db: FaderScale.db(gain: Float(gain))) }

    final class Coordinator: NSObject {
        var parent: FaderSliderView
        init(_ parent: FaderSliderView) { self.parent = parent }
        @objc func changed(_ s: NSSlider) { parent.gain = Double(FaderScale.gain(db: FaderScale.db(position: s.doubleValue))) }
        func set(_ g: Float) { parent.gain = Double(g) }
    }
}

final class FaderSlider: NSSlider {
    var setGain: ((Float) -> Void)?
    var currentGain: (() -> Float)?

    override var acceptsFirstResponder: Bool { true }

    /// A click on the track sets the level under the pointer at once (no animation); the system
    /// slider then tracks the drag from there. Double-click: 0 dB.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            setGain?(1)
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        if let cell = cell as? NSSliderCell {
            let knob = cell.knobRect(flipped: isFlipped)
            if !knob.contains(p) {
                let track = cell.barRect(flipped: isFlipped).insetBy(dx: 0, dy: knob.height / 2)
                var frac = Double((p.y - track.minY) / max(track.height, 1))
                if isFlipped { frac = 1 - frac }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    doubleValue = min(maxValue, max(minValue, minValue + frac * (maxValue - minValue)))
                }
                sendAction(action, to: target)
            }
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let step = event.modifierFlags.contains(.shift) ? 0.1 : 1.0
        switch event.specialKey {
        case .upArrow?, .rightArrow?: stepBy(step)
        case .downArrow?, .leftArrow?: stepBy(-step)
        default: super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let d = event.scrollingDeltaY
        guard abs(d) > 0.5 else { return }
        // trackpads send many small deltas: one dB per notch-sized amount
        stepBy(d > 0 ? 1 : -1)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for db in FaderScale.presets {
            let item = NSMenuItem(title: db.isFinite ? (db > 0 ? "+" : "") + String(format: "%.0f dB", db) : "−∞ (off)",
                                  action: #selector(pickPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = db
            m.addItem(item)
        }
        return m
    }

    @objc private func pickPreset(_ item: NSMenuItem) {
        guard let db = item.representedObject as? Double else { return }
        setGain?(FaderScale.gain(db: db))
    }

    private func stepBy(_ db: Double) {
        guard let g = currentGain?() else { return }
        setGain?(FaderScale.gain(stepping: g, by: db))
    }
}
#endif

/// A level meter on the fader's scale, green to yellow to red, with its dB marks.
struct LevelMeter: View {
    var level: Float
    private static let marks: [Double] = [6, 0, -6, -12, -24, -40, -60]

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height, inset: CGFloat = 13
            let travel = h - 2 * inset
            let pos = FaderScale.position(db: FaderScale.db(gain: level))
            ZStack(alignment: .topLeading) {
                ForEach(Self.marks, id: \.self) { db in
                    Text(db > 0 ? "+\(Int(db))" : "\(Int(-db))")
                        .font(.system(size: 7.5, design: .monospaced)).foregroundStyle(WebTheme.secondaryText)
                        .position(x: 9, y: inset + travel * (1 - FaderScale.position(db: db)))
                }
                ZStack(alignment: .bottom) {
                    Rectangle().fill(Color.black.opacity(0.75))
                    LinearGradient(stops: [
                        .init(color: .green, location: 0),
                        .init(color: .green, location: FaderScale.position(db: -12)),
                        .init(color: .yellow, location: FaderScale.position(db: -3)),
                        .init(color: .red, location: FaderScale.position(db: 0)),
                        .init(color: .red, location: 1),
                    ], startPoint: .bottom, endPoint: .top)
                    .mask(alignment: .bottom) { Rectangle().frame(height: travel * pos) }
                }
                .frame(width: 6, height: travel)
                .position(x: 23, y: inset + travel / 2)
            }
        }
        .frame(width: 28)
        .allowsHitTesting(false)
    }
}
