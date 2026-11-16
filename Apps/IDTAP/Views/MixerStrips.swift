import SwiftUI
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
                readout(FaderScale.text(FaderScale.db(gain: Float(gain))))
                    .tip("Fader level (dB)")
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

/// The fader: a groove with dB marks and a cap; drag it, double-click for 0 dB.
struct Fader: View {
    @Binding var gain: Double
    @State private var dragStart: Double?
    private static let marks: [Double] = [6, 0, -6, -12, -24, -40, -60]

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height, capH: CGFloat = 26
            let travel = h - capH
            let pos = FaderScale.position(db: FaderScale.db(gain: Float(gain)))
            ZStack(alignment: .topLeading) {
                // Marks on the left.
                ForEach(Self.marks, id: \.self) { db in
                    let y = capH / 2 + travel * (1 - FaderScale.position(db: db))
                    Rectangle().fill(WebTheme.g(db == 0 ? 0.85 : 0.5, db == 0 ? 0.15 : 0.5))
                        .frame(width: db == 0 ? 9 : 5, height: 1)
                        .position(x: db == 0 ? 4.5 : 2.5, y: y)
                }
                // The groove.
                RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.7))
                    .frame(width: 4, height: travel)
                    .position(x: geo.size.width / 2 + 3, y: h / 2)
                // The cap.
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [WebTheme.g(0.78, 0.98), WebTheme.g(0.52, 0.80)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(Color.white).frame(height: 1.5))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.black.opacity(0.4), lineWidth: 0.5))
                    .frame(width: 22, height: capH)
                    .position(x: geo.size.width / 2 + 3, y: capH / 2 + travel * (1 - pos))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let start = dragStart ?? pos
                    if dragStart == nil { dragStart = start }
                    let p = min(1, max(0, start - Double(g.translation.height / max(travel, 1))))
                    gain = Double(FaderScale.gain(db: FaderScale.db(position: p)))
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) { gain = 1 }
        }
        .frame(width: 34)
        .tip("Level: drag the fader; double-click for 0 dB")
    }
}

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
