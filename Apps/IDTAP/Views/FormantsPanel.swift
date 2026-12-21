import SwiftUI
import IDTAPAudio
import IDTAPCore
import IDTAPScore

/// The Formants panel: three lanes (F1, F2, F3) of formant trajectories drawn by hand on the editing vocal
/// track, independently of its notes and of each other, as pitch is drawn; the vowel at the playhead; and
/// the track's voice constants. Over the same stretch of time as the plot above it. Where a lane is silent
/// the voice sings its own formant (dashed). Every change is one undoable edit, saved in the file.
struct FormantsPanel: View {
    @Bindable var document: DocumentSession
    @State private var baseCache = BaseCache()
    /// The lanes while something is being dragged (committed when the drag ends).
    @State private var draft: FormantTrack?
    @State private var lane = 0
    @State private var tool: Tool = .select
    @State private var shape = 1
    /// The selected trajectory of the active lane.
    @State private var selected: Int?
    /// Points clicked in Draw, (time, sung Hz).
    @State private var pending: [(Double, Double)] = []
    @State private var drag: Drag?
    @State private var message: String?
    @State private var voiceDraft: FileVoice?

    final class BaseCache { var value: DocumentSession.FormantBase? }
    enum Tool { case select, draw }
    enum Drag { case handle(traj: Int, handle: Int), none }

    static let cardHeight = WebTheme.mixerHeight - 20
    static let laneNames = ["F1", "F2", "F3"]
    static let colors = [Color(red: 0.27, green: 0.47, blue: 0.97), Color(red: 0.90, green: 0.47, blue: 0.10),
                         Color(red: 0.10, green: 0.65, blue: 0.57)]
    static let hzRange = (150.0, 4500.0)
    /// The longest stretch the voice's own formants are drawn for (they are measured each time it moves).
    static let maxBaseSeconds = 120.0

    var body: some View {
        PanelCards {
            if let problem = document.formantProblem {
                card("Formants", symbol: "mouth", width: 420) { PanelNote(problem) }
            } else {
                let ft = draft ?? document.formantTrack
                let scale = (voiceDraft.map { $0.tractScale }) ?? document.voice(forTrack: document.editingTrack).tractScale
                let view = (document.viewport.timeStart, document.viewport.timeEnd)
                let base = view.1 - view.0 <= Self.maxBaseSeconds
                    ? document.formantBase(from: view.0, to: view.1, cached: baseCache.value) : nil
                let _ = { baseCache.value = base ?? baseCache.value }()
                card("Formant lanes", symbol: "waveform.path", width: 630) { lanesEditor(ft, scale: scale, base: base, view: view) }
                card("At the playhead", symbol: "mouth", width: 226) { atPlayhead(ft, scale: scale, base: base) }
                card("Voice constants", symbol: "person.wave.2", width: 240) { voiceConstants(ft) }
            }
        }
        .onChange(of: lane) { _, _ in selected = nil; pending = [] }
        .onChange(of: document.editingTrack) { _, _ in selected = nil; pending = []; draft = nil; voiceDraft = nil }
    }

    // MARK: Geometry

    private static let inset = (l: CGFloat(40), r: CGFloat(8), t: CGFloat(6), b: CGFloat(16))
    private static func norm(_ f: Double, _ r: (Double, Double)) -> CGFloat {
        CGFloat((log2(min(max(f, r.0), r.1)) - log2(r.0)) / (log2(r.1) - log2(r.0)))
    }
    private static func denorm(_ t: CGFloat, _ r: (Double, Double)) -> Double { exp2(log2(r.0) + Double(t) * (log2(r.1) - log2(r.0))) }
    static func hzLabel(_ hz: Double) -> String {
        guard hz >= 1000 else { return "\(Int(hz))" }
        let k = hz / 1000
        return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
    }

    private struct Map {
        var size: CGSize
        var view: (Double, Double)
        var plot: CGRect { CGRect(x: inset.l, y: inset.t, width: size.width - inset.l - inset.r, height: size.height - inset.t - inset.b) }
        func x(_ t: Double) -> CGFloat { plot.minX + CGFloat((t - view.0) / max(view.1 - view.0, 1e-6)) * plot.width }
        func t(_ x: CGFloat) -> Double { view.0 + Double((x - plot.minX) / plot.width) * (view.1 - view.0) }
        func y(_ hz: Double) -> CGFloat { plot.maxY - FormantsPanel.norm(hz, FormantsPanel.hzRange) * plot.height }
        func hz(_ y: CGFloat) -> Double { FormantsPanel.denorm((plot.maxY - y) / plot.height, FormantsPanel.hzRange) }
    }

    // MARK: Lanes

    private func lanesEditor(_ ft: FormantTrack, scale: Double, base: DocumentSession.FormantBase?, view: (Double, Double)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            toolbar(ft)
            GeometryReader { geo in
                let map = Map(size: geo.size, view: view)
                Canvas { g, _ in draw(&g, map: map, ft: ft, scale: scale, base: base) }
                    .contentShape(Rectangle())
                    .gesture(gesture(map: map, ft: ft, scale: scale))
                    .accessibilityLabel("Formant lanes F1, F2 and F3 over the visible time. \(Self.laneNames[lane]) is being edited.")
            }
            .frame(height: 220)
            Text(message ?? hint(ft))
                .font(.system(size: 10.5)).foregroundStyle(message == nil ? WebTheme.secondaryText : Color.orange)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!document.isEditable)
    }

    private func hint(_ ft: FormantTrack) -> String {
        switch tool {
        case .select:
            return "Drag a point of \(Self.laneNames[lane]) up or down to change it, sideways to move it in time. Click a curve to select it. Dashed: the voice's own formants where a lane is silent."
        case .draw:
            let need = FormantTrajectory.pointCount(shape)
            let total = shape == 0 ? 2 : need.lowerBound
            return pending.isEmpty
                ? "Click into a silence of \(Self.laneNames[lane]) to start a \(Trajectory.names[shape]) (\(shape == 6 ? "click 2 or more points, then Done" : "\(total) clicks"))."
                : "\(pending.count) point\(pending.count == 1 ? "" : "s") placed. \(shape == 6 ? "Click more, then Done." : "Click \(total - pending.count) more.")"
        }
    }

    private func toolbar(_ ft: FormantTrack) -> some View {
        HStack(spacing: 8) {
            Picker("Lane", selection: $lane) {
                ForEach(0..<3, id: \.self) { Text(Self.laneNames[$0]).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 130)
            .tip("The formant to draw and edit; the other two are shown faded")
            Picker("Tool", selection: $tool) {
                Text("Select").tag(Tool.select)
                Text("Draw").tag(Tool.draw)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 120)
            .onChange(of: tool) { _, _ in pending = []; message = nil }
            Picker("Shape", selection: Binding(get: { shape }, set: { newShape in
                shape = newShape
                // with a trajectory selected, the shape changes it
                if tool == .select, let i = selected { edit(ft, "Formant shape") { $0.lanes[lane].retype(at: i, to: newShape) } }
            })) {
                ForEach(FormantTrajectory.shapes, id: \.self) { Text(Trajectory.names[$0]).tag($0) }
            }
            .labelsHidden().frame(width: 170)
            .tip("The shape to draw with, or the selected trajectory's shape")
            if tool == .draw {
                Button("Done") { commitPending(ft) }.buttonStyle(WebButtonStyle()).disabled(pending.count < 2)
                Button("Cancel") { pending = []; message = nil }.buttonStyle(WebButtonStyle()).disabled(pending.isEmpty)
            } else {
                Button("Delete") {
                    guard let i = selected else { return }
                    edit(ft, "Delete formant trajectory") { $0.lanes[lane].remove(at: i) }
                    selected = nil
                }
                .buttonStyle(WebButtonStyle()).disabled(selected == nil)
                .tip("Make the selected trajectory silent: the voice sings its own formant there")
                Button("Play") { playSelected(ft) }.buttonStyle(WebButtonStyle()).disabled(selected == nil)
                    .tip("Play the selected trajectory's stretch of the voice, with a little either side")
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    private func draw(_ g: inout GraphicsContext, map: Map, ft: FormantTrack, scale: Double, base: DocumentSession.FormantBase?) {
        let p = map.plot
        g.stroke(Path(p), with: .color(PanelTheme.cardBorder), lineWidth: 1)
        for hz in [200.0, 300, 500, 700, 1000, 1500, 2000, 3000, 4000] {
            let y = map.y(hz)
            var line = Path(); line.move(to: CGPoint(x: p.minX, y: y)); line.addLine(to: CGPoint(x: p.maxX, y: y))
            g.stroke(line, with: .color(PanelTheme.cardBorder.opacity(0.5)), lineWidth: 0.5)
            g.draw(Text(Self.hzLabel(hz)).font(.system(size: 9)).foregroundColor(WebTheme.secondaryText), at: CGPoint(x: p.minX - 16, y: y))
        }
        // the voice's own formants, dashed
        if let b = base {
            let f = VocalFormants.formants(rows: b.rows, frames: b.frames)
            let sung = b.input.f0.map { $0 > 0 }
            for q in 0..<3 {
                var path = Path(), open = false
                for k in 0..<min(b.frames, f[q].count) {
                    guard sung.indices.contains(k), sung[k], f[q][k] > 0 else { open = false; continue }
                    let pt = CGPoint(x: map.x(b.origin + Double(k) / VocalPart.frameRate), y: map.y(f[q][k]))
                    if open { path.addLine(to: pt) } else { path.move(to: pt); open = true }
                }
                g.stroke(path, with: .color(Self.colors[q].opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        // the lanes: the active one on top
        for q in [0, 1, 2].filter({ $0 != lane }) + [lane] {
            let active = q == lane
            let l = ft.lanes[q]
            for (i, s) in l.starts.enumerated() {
                let tr = l.trajectories[i]
                guard !tr.isSilent, s + tr.durTot >= map.view.0, s <= map.view.1 else { continue }
                var path = Path()
                let steps = max(8, Int(map.x(s + tr.durTot) - map.x(s)) / 2)
                for j in 0...steps {
                    let x = Double(j) / Double(steps)
                    guard let v = tr.value(at: x) else { continue }
                    let pt = CGPoint(x: map.x(s + x * tr.durTot), y: map.y(v * scale))
                    if j == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                let isSel = active && selected == i
                g.stroke(path, with: .color(Self.colors[q].opacity(active ? 1 : 0.4)), lineWidth: isSel ? 3.5 : (active ? 2 : 1.5))
                guard active else { continue }
                for (h, x) in tr.handleXs.enumerated() {
                    let hz = tr.hz[tr.point(ofHandle: h)] * scale
                    let c = CGPoint(x: map.x(s + x * tr.durTot), y: map.y(hz))
                    let r: CGFloat = isSel ? 5 : 4
                    g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Self.colors[q]))
                    g.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(0.8)), lineWidth: 1)
                }
            }
        }
        // points placed in Draw
        for (t, hz) in pending {
            let c = CGPoint(x: map.x(t), y: map.y(hz))
            g.stroke(Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)), with: .color(Self.colors[lane]), lineWidth: 2)
        }
        // the playhead
        let px = map.x(document.playheadTime)
        if px >= p.minX, px <= p.maxX {
            var line = Path(); line.move(to: CGPoint(x: px, y: p.minY)); line.addLine(to: CGPoint(x: px, y: p.maxY))
            g.stroke(line, with: .color(.orange.opacity(0.8)), lineWidth: 1)
        }
        g.draw(Text(String(format: "%.1f s", map.view.0)).font(.system(size: 9)).foregroundColor(WebTheme.secondaryText),
               at: CGPoint(x: p.minX + 16, y: map.size.height - 6))
        g.draw(Text(String(format: "%.1f s", map.view.1)).font(.system(size: 9)).foregroundColor(WebTheme.secondaryText),
               at: CGPoint(x: p.maxX - 18, y: map.size.height - 6))
    }

    private func gesture(map: Map, ft: FormantTrack, scale: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard document.isEditable, tool == .select else { return }
                if drag == nil { drag = hit(map: map, ft: ft, scale: scale, at: v.startLocation) }
                guard case .handle(let i, let h)? = drag else { return }
                var d = draft ?? ft
                d.lanes[lane].setHz(at: i, handle: h, map.hz(v.location.y) / scale)
                d.lanes[lane].moveHandle(at: i, handle: h, to: map.t(v.location.x))
                draft = d
            }
            .onEnded { v in
                defer { drag = nil }
                guard document.isEditable else { return }
                if tool == .draw {
                    guard map.plot.contains(v.location) else { return }
                    pending.append((map.t(v.location.x), map.hz(v.location.y)))
                    pending.sort { $0.0 < $1.0 }
                    let need = shape == 0 ? 2 : FormantTrajectory.pointCount(shape).lowerBound
                    if shape != 6, pending.count >= need { commitPending(ft) }
                    return
                }
                if case .handle? = drag, let d = draft {
                    draft = nil
                    document.setFormantTrack(d, label: "Move formant point")
                } else if case Drag.none? = drag {
                    selected = nil
                }
            }
    }

    /// What a press in Select lands on: a point of the active lane (it selects that trajectory too), a
    /// curve (selects it), or nothing.
    private func hit(map: Map, ft: FormantTrack, scale: Double, at p: CGPoint) -> Drag {
        let l = ft.lanes[lane]
        var best: (Int, Int, CGFloat)?
        for (i, s) in l.starts.enumerated() {
            let tr = l.trajectories[i]
            guard !tr.isSilent else { continue }
            for (h, x) in tr.handleXs.enumerated() {
                let c = CGPoint(x: map.x(s + x * tr.durTot), y: map.y(tr.hz[tr.point(ofHandle: h)] * scale))
                let d = hypot(c.x - p.x, c.y - p.y)
                if d < 9, d < (best?.2 ?? .infinity) { best = (i, h, d) }
            }
        }
        if let (i, h, _) = best {
            selected = i
            if shape != l.trajectories[i].id { shapeQuietly(l.trajectories[i].id) }
            return .handle(traj: i, handle: h)
        }
        let t = map.t(p.x)
        if let (i, s) = l.locate(t), !l.trajectories[i].isSilent,
           let v = l.trajectories[i].value(at: (t - s) / l.trajectories[i].durTot), abs(map.y(v * scale) - p.y) < 8 {
            selected = i
            shapeQuietly(l.trajectories[i].id)
            return .none
        }
        return .none
    }

    /// Shows a selected trajectory's shape in the picker without retyping anything.
    private func shapeQuietly(_ id: Int) { if FormantTrajectory.shapes.contains(id) { shape = id } }

    private func commitPending(_ ft: FormantTrack) {
        guard pending.count >= 2 else { return }
        let scale = document.voice(forTrack: document.editingTrack).tractScale
        let pts = pending
        pending = []
        let start = pts.first!.0, dur = pts.last!.0 - start
        let hz = (shape == 0 ? [pts[0].1] : pts.map(\.1)).map { $0 / scale }
        var da: [Double]?
        if shape == 4 || shape == 5 || shape == 6, dur > 0 {
            da = zip(pts.dropFirst(), pts).map { ($0.0 - $1.0) / dur }
        }
        let tr = FormantTrajectory(id: shape, hz: hz, durTot: dur, durArray: da)
        var d = ft
        do {
            try d.lanes[lane].insert(tr, at: start)
            message = nil
            document.setFormantTrack(d, label: "Draw formant trajectory")
        } catch {
            message = "\(error)"
        }
    }

    private func edit(_ ft: FormantTrack, _ label: String, _ op: (inout FormantTrack) -> Void) {
        var d = ft
        op(&d)
        document.setFormantTrack(d, label: label)
    }

    private func playSelected(_ ft: FormantTrack) {
        guard let i = selected, ft.lanes[lane].trajectories.indices.contains(i) else { return }
        let s = ft.lanes[lane].starts[i]
        document.auditionFormants(from: s - 0.25, to: s + ft.lanes[lane].trajectories[i].durTot + 0.25)
    }

    // MARK: At the playhead

    private func atPlayhead(_ ft: FormantTrack, scale: Double, base: DocumentSession.FormantBase?) -> some View {
        let t = document.playheadTime
        let own: [Double]? = base.flatMap { b in
            let k = Int(((t - b.origin) * VocalPart.frameRate).rounded())
            let f = VocalFormants.formants(rows: b.rows, frames: b.frames)
            guard k >= 0, k < b.frames, b.input.f0.indices.contains(k), b.input.f0[k] > 0 else { return nil }
            return (0..<3).map { f[$0][k] }
        }
        let drawn = (0..<3).map { ft.lanes[$0].value(at: t).map { $0 * scale } }
        let now: [Double]? = (0..<3).allSatisfy({ drawn[$0] != nil || own != nil })
            ? VocalFormants.ordered((0..<3).map { drawn[$0] ?? own![$0] } + [VocalFormants.hzRange.upperBound]).prefix(3).map { $0 } : nil
        return VStack(alignment: .leading, spacing: 6) {
            if let now {
                VowelMiniChart(f: now, female: document.piece?.model?.instrumentation[safe: document.editingTrack] == .vocalF)
                    .frame(width: 202, height: 140)
                ForEach(0..<3, id: \.self) { q in
                    HStack {
                        Text(Self.laneNames[q]).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Self.colors[q])
                        Text("\(Int(now[q].rounded())) Hz").font(.system(size: 11.5, design: .monospaced))
                        Spacer()
                        Text(drawn[q] != nil ? "drawn" : "voice's own").font(.system(size: 10)).foregroundStyle(WebTheme.secondaryText)
                    }
                }
            } else {
                PanelNote(String(format: "Nothing is sung at the playhead (%.2f s). Move it onto a note to see its vowel.", t))
            }
        }
    }

    // MARK: Voice constants

    private func voiceConstants(_ ft: FormantTrack) -> some View {
        let preset = document.presetVoice
        let fromFile = ft.voice
        let shown = voiceDraft ?? fromFile ?? FileVoice(openPhase: preset.openPhase, tiltDb: preset.tiltDb,
                                                       tractScale: preset.tractScale, bandwidthScale: preset.bandwidthScale)
        func slider(_ label: String, _ kp: WritableKeyPath<FileVoice, Double>, _ range: ClosedRange<Double>, _ fmt: String, help: String) -> some View {
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(label)
                    Spacer()
                    Text(String(format: fmt, shown[keyPath: kp])).font(.system(size: 11, design: .monospaced)).foregroundStyle(WebTheme.secondaryText)
                }
                Slider(value: Binding(get: { shown[keyPath: kp] }, set: { var v = shown; v[keyPath: kp] = $0; voiceDraft = v }),
                       in: range, onEditingChanged: { editing in
                           guard !editing, let v = voiceDraft else { return }
                           var d = ft
                           d.voice = v.clamped
                           voiceDraft = nil
                           document.setFormantTrack(d, label: "Voice constants")
                       })
                    .controlSize(.mini)
            }
            .tip(help)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(fromFile == nil ? "From the singer's voice preset. Move a slider to set them for this track." : "Set in this file for this track.")
                .font(.system(size: 10.5)).foregroundStyle(WebTheme.secondaryText).fixedSize(horizontal: false, vertical: true)
            slider("Tract scale", \.tractScale, FileVoice.tractScaleRange, "×%.2f", help: "Multiplies every formant, drawn or not: a longer vocal tract is lower")
            slider("Bandwidth", \.bandwidthScale, FileVoice.bandwidthScaleRange, "×%.2f", help: "How wide the formant peaks are: wider is softer, narrower is ringing")
            slider("Open phase", \.openPhase, FileVoice.openPhaseRange, "%.2f", help: "How long the vocal folds stay open in each cycle: longer is breathier")
            slider("Tilt", \.tiltDb, FileVoice.tiltRange, "%.1f dB", help: "Darkens the voice: dB less at 3 kHz")
            Button("Back to preset") {
                var d = ft
                d.voice = nil
                document.setFormantTrack(d, label: "Voice constants from preset")
            }
            .buttonStyle(WebButtonStyle()).controlSize(.small).disabled(fromFile == nil)
        }
        .disabled(!document.isEditable)
    }

    // MARK: Card

    private func card<C: View>(_ title: String, symbol: String, width: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.6)
            }
            .foregroundStyle(PanelTheme.header)
            content().font(.system(size: 12))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: width, height: Self.cardHeight, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 9).fill(PanelTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(PanelTheme.cardBorder, lineWidth: 1))
    }
}

/// A small vowel chart: F1 down, F2 right to left (both logarithmic), the English vowels for reference and
/// the vowel now as a dot.
struct VowelMiniChart: View {
    var f: [Double]
    var female: Bool

    /// Hillenbrand et al. (1995), averages for men and for women, [F1, F2].
    static let landmarks: [(String, [Double], [Double])] = [
        ("i", [342, 2322], [437, 2761]), ("ɪ", [427, 2034], [483, 2365]), ("e", [476, 2089], [536, 2530]),
        ("ɛ", [580, 1799], [731, 2058]), ("æ", [588, 1952], [669, 2349]), ("ɑ", [768, 1333], [936, 1551]),
        ("ɔ", [652, 997], [781, 1136]), ("o", [497, 910], [555, 1035]), ("ʊ", [469, 1122], [519, 1225]),
        ("u", [378, 997], [459, 1105]), ("ʌ", [623, 1200], [753, 1426]), ("ɝ", [474, 1379], [523, 1588])]

    var body: some View {
        Canvas { g, sz in
            let r1 = (200.0, 1200.0), r2 = (600.0, 3000.0)
            func n(_ v: Double, _ r: (Double, Double)) -> CGFloat { CGFloat((log2(min(max(v, r.0), r.1)) - log2(r.0)) / (log2(r.1) - log2(r.0))) }
            let x = { (f2: Double) in 6 + (1 - n(f2, r2)) * (sz.width - 12) }
            let y = { (f1: Double) in 6 + n(f1, r1) * (sz.height - 12) }
            g.stroke(Path(CGRect(origin: .zero, size: sz)), with: .color(PanelTheme.cardBorder), lineWidth: 1)
            for l in Self.landmarks {
                let v = female ? l.2 : l.1
                g.draw(Text(l.0).font(.system(size: 12, weight: .semibold)).foregroundColor(WebTheme.secondaryText), at: CGPoint(x: x(v[1]), y: y(v[0])))
            }
            let c = CGPoint(x: x(f[1]), y: y(f[0]))
            g.fill(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(Color(red: 0.84, green: 0.20, blue: 0.42)))
        }
        .accessibilityLabel("Vowel chart at the playhead: F1 \(Int(f[0])) Hz, F2 \(Int(f[1])) Hz")
    }
}
