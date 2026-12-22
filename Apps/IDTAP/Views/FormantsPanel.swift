import SwiftUI
import AppKit
import IDTAPAudio
import IDTAPCore
import IDTAPScore

/// The Formants panel: three lanes (F1, F2, F3) of formant trajectories on the editing vocal track. Where
/// nothing is drawn, a lane shows the voice's own formant fitted into trajectories (lighter); editing one
/// makes it drawn. Points are edited as pitch points are (FormantLaneView); trajectories in a sequence meet
/// end to start. The three lanes have their points at the same times: a point moved in time moves in all
/// three, and a point added to one lane is a point of the others too (their Hz stay their own).
/// Four consonant lanes (voicing AV, nasality NC, noise level AF, noise centre FC) are drawn the same way,
/// one at a time, with bursts, closures and voice-onset delays placed over them (right-click). Also the vowel at the playhead and the track's voice constants. Every change is one
/// undoable edit, saved in the file.
struct FormantsPanel: View {
    @Bindable var document: DocumentSession
    /// (IDTAP_FORMANT_LANE=n, 0-based, opens on that lane: for the app's snapshots.)
    @State private var lane = Int(ProcessInfo.processInfo.environment["IDTAP_FORMANT_LANE"] ?? "").map { min(max($0, 0), 6) } ?? 0
    @State private var tool: Tool = .select
    @State private var shape = 1
    /// The selected trajectory, by its start time (indices change as the voice's own are fitted again).
    @State private var selectedStart: Double?
    @State private var selectedDot: Int?
    /// Points clicked in Draw, (time, sung Hz).
    @State private var pending: [(Double, Double)] = []
    /// The lanes while a point is dragged, and the lanes the drag started from.
    @State private var dragLanes: [FormantLane]?
    @State private var dragBase: [FormantLane]?
    @State private var message: String?
    @State private var voiceDraft: FileVoice?
    /// The plot's own time and Hz window; nil time: the main plot's.
    @State private var zoomTime: (Double, Double)?
    @State private var hzWindow = (150.0, 4500.0)
    @State private var fcWindow = (200.0, 16000.0)
    /// The events while one is dragged.
    @State private var dragEvents: [VocalEvent]?

    enum Tool { case select, draw }

    static let cardHeight = WebTheme.mixerHeight - 20
    static let laneNames = ["F1", "F2", "F3", "AV", "NC", "AF", "FC"]
    static let laneTitles = ["F1", "F2", "F3", "Voicing", "Nasality", "Noise level", "Noise centre"]
    static let rgb: [(Double, Double, Double)] = [(0.27, 0.47, 0.97), (0.90, 0.47, 0.10), (0.10, 0.65, 0.57),
                                                  (0.55, 0.36, 0.85), (0.85, 0.30, 0.55), (0.55, 0.50, 0.40), (0.45, 0.60, 0.20)]
    static let colors = rgb.map { Color(red: $0.0, green: $0.1, blue: $0.2) }
    static let nsColors = rgb.map { NSColor(red: $0.0, green: $0.1, blue: $0.2, alpha: 1) }

    /// Whether an F lane is being edited (else consonant lane `lane - 3`).
    private var isF: Bool { lane < 3 }
    private var cIdx: Int { lane - 3 }
    /// The lanes the plot shows and edits: F1–F3, or the one consonant lane; and which is active.
    private func plotLanes(_ shown: [FormantLane]) -> [FormantLane] { isF ? shown : [document.formantTrack.consonant[cIdx]] }
    private var activeIdx: Int { isF ? lane : 0 }
    /// Where the edited lane's points may go, as held.
    private var range: ClosedRange<Double> { isF ? VocalFormants.hzRange : FormantTrack.internalRange(consonant: cIdx) }
    private var axis: FormantLaneView.Axis { isF ? .hz(60...8000) : (cIdx == FormantTrack.fc ? .hz(FormantTrack.fcRange) : .unit) }

    var body: some View {
        PanelCards {
            if let problem = document.formantProblem {
                card("Formants", symbol: "mouth", width: 420) { PanelNote(problem) }
            } else {
                let ft = document.formantTrack
                let shown = document.formantLanes
                let scale = voiceDraft?.tractScale ?? document.voice(forTrack: document.editingTrack).tractScale
                card("Formant lanes", symbol: "waveform.path", width: 780) { lanesEditor(shown, scale: scale) }
                card("At the playhead", symbol: "mouth", width: 226) { atPlayhead(shown, scale: scale) }
                card("Voice constants", symbol: "person.wave.2", width: 240) { voiceConstants(ft) }
            }
        }
        .onChange(of: lane) { _, _ in clearSelection(); pending = [] }
        .onChange(of: document.editingTrack) { _, _ in clearSelection(); pending = []; voiceDraft = nil }
    }

    private func clearSelection() { selectedStart = nil; selectedDot = nil; dragLanes = nil; dragBase = nil; dragEvents = nil }

    private func selectedIndex(_ l: FormantLane) -> Int? {
        guard let s = selectedStart, let (i, _) = l.locate(s + 1e-6), !l.trajectories[i].isSilent else { return nil }
        return i
    }

    private var window: FormantLaneView.Window {
        let t = zoomTime ?? (document.viewport.timeStart, document.viewport.timeEnd)
        let v = isF ? hzWindow : (cIdx == FormantTrack.fc ? fcWindow : (exp2(-0.05), exp2(1.05)))
        return .init(t0: t.0, t1: t.1, lo: v.0, hi: v.1)
    }

    // MARK: Lanes

    private func lanesEditor(_ shown: [FormantLane], scale: Double) -> some View {
        let base = plotLanes(shown)
        let lanes = dragLanes ?? base
        let a = activeIdx
        let l = lanes[a]
        let sel = selectedIndex(l)
        let s = isF ? scale : 1
        return VStack(alignment: .leading, spacing: 6) {
            toolbar(l, sel: sel, scale: s)
            LaneHost(lanes: lanes, active: a, scale: s, selected: sel, selectedDot: selectedDot, pending: pending,
                     drawing: tool == .draw, window: window, playhead: document.playheadTime, editable: document.isEditable,
                     colors: isF ? Array(Self.nsColors[0..<3]) : [Self.nsColors[lane]], axis: axis,
                     events: dragEvents ?? document.formantTrack.events, handlers: handlers(base, scale: s))
                .frame(height: 214)
                .accessibilityLabel("Formant lanes. \(Self.laneTitles[lane]) is being edited.")
            Text(message ?? hint(l, sel: sel))
                .font(.system(size: 10.5)).foregroundStyle(message == nil ? WebTheme.secondaryText : Color.orange)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func hint(_ l: FormantLane, sel: Int?) -> String {
        if !isF, tool != .draw, sel == nil {
            let what = ["Voicing, 0–1: 0 is voiceless (p, t, s), 1 fully voiced.",
                        "Nasality, 0–1: how open the nose is; it spreads into the vowels beside a nasal.",
                        "Noise level, 0–1: frication and aspiration. Where it sits is the FC lane.",
                        "Noise centre, Hz: s 5–8 kHz, ʃ 2.5–4 kHz, f and θ broad, h near the vowel's formants."][cIdx]
            return what + " Blank: the voice's own. Draw to set it; right-click to add a closure, burst or VOT, drag one to move it."
        }
        if tool == .draw {
            let need = shape == 0 ? 2 : FormantTrajectory.pointCount(shape).lowerBound
            return pending.isEmpty
                ? "Click where a \(Trajectory.names[shape]) starts (\(shape == 6 ? "2 or more points, then Return" : "\(need) clicks")). It replaces the voice's own there; an end near a drawn one joins it."
                : "\(pending.count) point\(pending.count == 1 ? "" : "s"). \(shape == 6 ? "More, then Return." : "\(need - pending.count) more.") Click a point to remove it; Escape cancels."
        }
        if let i = sel {
            return l.trajectories[i].fromVoice
                ? "The voice's own formant here. Drag a point to change it (then it is drawn). Double-click to cut; right-click for more."
                : "Drag a point; arrows nudge the selected point (⌥ ×5). Double-click to cut, Delete to give it back to the voice; right-click for more."
        }
        return "Click a curve to select it. Lighter: the voice's own formants; solid: drawn. F1–F3 share their points' times: move one sideways and all three move. Pinch or ⌘-scroll to zoom."
    }

    private func toolbar(_ l: FormantLane, sel: Int?, scale: Double) -> some View {
        HStack(spacing: 6) {
            Picker("Lane", selection: $lane) { ForEach(0..<7, id: \.self) { Text(Self.laneNames[$0]).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                .tip("The lane to edit: F1–F3 (the other two faded), or voicing (AV), nasality (NC), noise level (AF), noise centre (FC)")
            Picker("Tool", selection: $tool) { Text("Select").tag(Tool.select); Text("Draw").tag(Tool.draw) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 110)
                .onChange(of: tool) { _, _ in pending = []; message = nil }
            Picker("Shape", selection: Binding(get: { sel.map { l.trajectories[$0].id } ?? shape }, set: { setShape($0, l, sel) })) {
                ForEach(FormantTrajectory.shapes, id: \.self) { Text(Trajectory.names[$0]).tag($0) }
            }
            .labelsHidden().frame(width: 150)
            .tip("The selected trajectory's shape, or the shape to draw (keys 1–7)")
            Button("Play") { play(l, sel) }.buttonStyle(WebButtonStyle()).disabled(sel == nil)
                .tip("Play the selected trajectory's stretch of the voice, with a little either side")
            Spacer(minLength: 0)
            Button { zoom(0.67) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(WebButtonStyle()).tip("Zoom out in time")
            Button { zoom(1.5) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(WebButtonStyle()).tip("Zoom in in time")
            Button("Follow plot") { zoomTime = nil; hzWindow = (150, 4500) }.buttonStyle(WebButtonStyle())
                .disabled(zoomTime == nil && hzWindow == (150, 4500))
                .tip("Show the same time as the main plot again, and the whole Hz range")
        }
        .controlSize(.small)
    }

    private func zoom(_ f: Double) {
        let w = window
        let c = (w.t0 + w.t1) / 2, span = min(max((w.t1 - w.t0) / f, 0.2), 3600)
        let t0 = max(0, c - span / 2)
        zoomTime = (t0, t0 + span)
    }

    // MARK: Edits

    /// Commits lane `lane` as edited (`l`), the other two as shown; a consonant lane on its own.
    private func commit(_ l: FormantLane, _ label: String, select: Double? = nil) {
        guard isF else { commitConsonant(l, label, select: select); return }
        var lanes = document.formantLanes
        lanes[lane] = l
        commitAll(lanes, label, select: select)
    }

    private func commitConsonant(_ l: FormantLane, _ label: String, select: Double? = nil) {
        var ft = document.formantTrack
        ft.consonant[cIdx] = l
        document.setFormantTrack(ft, label: "\(Self.laneTitles[lane]): \(label.lowercased())")
        if let s = select { selectedStart = s }
        message = nil
    }

    /// Commits the plot's lanes as edited: F1–F3 together, or the consonant lane.
    private func commitSet(_ lanes: [FormantLane], _ label: String, select: Double? = nil) {
        if isF { commitAll(lanes, label, select: select) } else { commitConsonant(lanes[0], label, select: select) }
    }

    private func commitAll(_ lanes: [FormantLane], _ label: String, select: Double? = nil) {
        document.commitFormantLanes(lanes, label: label)
        if let s = select { selectedStart = s }
        message = nil
    }

    private func setShape(_ id: Int, _ l: FormantLane, _ sel: Int?) {
        shape = id
        guard tool == .select, let i = sel, l.trajectories[i].id != id else { return }
        var e = l; e.retype(at: i, to: id)
        commit(e, "Formant shape")
    }

    private func play(_ l: FormantLane, _ sel: Int?) {
        guard let i = sel else { return }
        let s = l.starts[i]
        document.auditionFormants(from: s - 0.25, to: s + l.trajectories[i].durTot + 0.25)
    }

    private func handlers(_ shown: [FormantLane], scale: Double) -> LaneHost.Handlers {
        let a = activeIdx
        let l = shown[a]
        var h = LaneHost.Handlers()
        h.select = { i in
            selectedStart = i.map { l.starts[$0] }
            message = nil
        }
        h.selectDot = { selectedDot = $0 }
        h.dragPoint = { i, k, t, hz, ended in
            let base = dragBase ?? shown
            if dragBase == nil { dragBase = shown }
            var e = base
            let tr = base[a].trajectories[i]
            e[a].setHz(at: i, handle: k, hz / scale, range: range)
            // in time, an F point moves in all three F lanes
            if isF, tr.handleXs.indices.contains(k) {
                FormantTrack.movePoint(&e, at: base[a].starts[i] + tr.handleXs[k] * tr.durTot, to: t, edited: a)
            } else if !isF {
                e[a].moveHandle(at: i, handle: k, to: t)
            }
            if ended {
                dragLanes = nil; dragBase = nil
                selectedDot = k
                commitSet(e, "Move formant point", select: e[a].starts[i])
            } else {
                dragLanes = e
            }
        }
        h.dragSlope = { i, hz, ended in
            let base = dragBase ?? shown
            if dragBase == nil { dragBase = shown }
            var e = base
            if let s = e[a].trajectories[i].slope(puttingMiddleAt: hz / scale) { e[a].setSlope(at: i, s) }
            if ended { dragLanes = nil; dragBase = nil; commitSet(e, "Formant slope") } else { dragLanes = e }
        }
        h.drawClick = { t, hz in
            pending.append((t, hz))
            pending.sort { $0.0 < $1.0 }
            let need = shape == 0 ? 2 : FormantTrajectory.pointCount(shape).lowerBound
            if shape != 6, pending.count >= need { commitPending(scale: scale) }
        }
        h.removePending = { k in if pending.indices.contains(k) { pending.remove(at: k) } }
        h.cut = { i, t in
            var e = l
            guard e.cut(at: i, time: t) != nil else { message = "Too near an end to cut there."; return }
            commit(e, "Cut formant trajectory", select: l.starts[i])
            selectedDot = nil
        }
        h.menu = { i, t, ev in menu(l, i, t, ev) }
        h.dragEvent = { i, t, ended in
            var ev = document.formantTrack.events
            guard ev.indices.contains(i) else { return }
            ev[i].t = max(0, t)
            if ended {
                dragEvents = nil
                var ft = document.formantTrack
                ft.events = ev.sorted { $0.t < $1.t }
                document.setFormantTrack(ft, label: "Move \(Self.eventName(ev[i].kind))")
            } else {
                dragEvents = ev
            }
        }
        h.key = { key(shown, $0) }
        h.window = { w in
            zoomTime = (w.t0, w.t1)
            if isF { hzWindow = (w.lo, w.hi) } else if cIdx == FormantTrack.fc { fcWindow = (w.lo, w.hi) }
        }
        return h
    }

    static func eventName(_ k: VocalEvent.Kind) -> String {
        switch k { case .burst: return "burst"; case .closure: return "closure"; case .vot: return "voice-onset delay" }
    }

    /// Adding events at t, or deleting the one under the pointer.
    private func eventItems(_ t: Double, _ ev: Int?) -> [FormantLaneView.MenuItem] {
        let events = document.formantTrack.events
        var items: [FormantLaneView.MenuItem] = [.init(title: "-")]
        for k in VocalEvent.Kind.allCases {
            items.append(.init(title: "Add \(Self.eventName(k).capitalized) Here") {
                var ft = document.formantTrack
                ft.events.append(VocalEvent(t: max(0, t), kind: k))
                ft.events.sort { $0.t < $1.t }
                document.setFormantTrack(ft, label: "Add \(Self.eventName(k))")
            })
        }
        if let ev, events.indices.contains(ev) {
            items.append(.init(title: "Delete This \(Self.eventName(events[ev].kind).capitalized)") {
                var ft = document.formantTrack
                ft.events.remove(at: ev)
                document.setFormantTrack(ft, label: "Delete \(Self.eventName(events[ev].kind))")
            })
        }
        return items
    }

    private func menu(_ l: FormantLane, _ i: Int?, _ t: Double, _ ev: Int?) -> [FormantLaneView.MenuItem] {
        guard let i else { return [.init(title: "Follow Plot") { zoomTime = nil; hzWindow = (150, 4500); fcWindow = (200, 16000) }] + eventItems(t, ev) }
        let tr = l.trajectories[i]
        return [
            .init(title: "Shape", children: FormantTrajectory.shapes.map { id in
                .init(title: Trajectory.names[id], checked: tr.id == id) { var e = l; e.retype(at: i, to: id); commit(e, "Formant shape") }
            }),
            .init(title: "Cut in Two Here") { var e = l; if e.cut(at: i, time: t) != nil { commit(e, "Cut formant trajectory") } },
            .init(title: tr.fromVoice ? "Delete (it is the voice's own)" : "Delete: Back to the Voice's Own", enabled: !tr.fromVoice) { delete(l, i) },
            .init(title: "-"),
            .init(title: "Play") { play(l, i) },
            .init(title: "\(Self.laneNames[lane]): All Back to the Voice's Own") { resetLane() },
        ] + eventItems(t, ev)
    }

    private func delete(_ l: FormantLane, _ i: Int) {
        guard !l.trajectories[i].fromVoice else { message = "That is the voice's own formant: there is nothing drawn to delete."; return }
        var e = l; e.remove(at: i)
        commit(e, "Delete formant trajectory")
        clearSelection()
    }

    private func resetLane() {
        var ft = document.formantTrack
        if isF { ft.lanes[lane] = FormantLane() } else { ft.consonant[cIdx] = FormantLane() }
        document.setFormantTrack(ft, label: "\(Self.laneNames[lane]) back to the voice's own")
        clearSelection()
    }

    /// The keys, as on the main plot.
    private func key(_ shown: [FormantLane], _ k: FormantLaneView.Key) -> Bool {
        let a = activeIdx
        let l = shown[a]
        let sel = selectedIndex(l)
        switch k {
        case .escape:
            if !pending.isEmpty { pending = [] } else if sel != nil { clearSelection() } else if tool == .draw { tool = .select }
            message = nil
            return true
        case .enter:
            if tool == .draw, pending.count >= 2 { commitPending(scale: document.voice(forTrack: document.editingTrack).tractScale) }
            return true
        case .delete:
            if let i = sel { delete(l, i) }
            return true
        case .shape(let n):
            setShape(FormantTrajectory.shapes[n - 1], l, sel)
            return true
        case .tab(let back):
            let sounding = l.trajectories.indices.filter { !l.trajectories[$0].isSilent }
            guard !sounding.isEmpty else { return true }
            let next: Int
            if let i = sel, let p = sounding.firstIndex(of: i) { next = sounding[(p + (back ? sounding.count - 1 : 1)) % sounding.count] }
            else { next = sounding.first { l.starts[$0] + l.trajectories[$0].durTot > window.t0 } ?? sounding[0] }
            selectedStart = l.starts[next]; selectedDot = nil
            return true
        case .arrow(let dx, let dy, let alt, let shift):
            guard let i = sel else {
                // nothing selected: move the view
                let w = window
                if dx != 0 { zoomTime = (max(0, w.t0 + Double(dx) * (w.t1 - w.t0) * 0.1), max(0, w.t0 + Double(dx) * (w.t1 - w.t0) * 0.1) + (w.t1 - w.t0)) }
                if dy != 0, isF { let f = pow(2, Double(dy) * 0.1 * log2(w.hi / w.lo)); hzWindow = (max(60, w.lo * f), min(8000, w.hi * f)) }
                return true
            }
            let tr = l.trajectories[i]
            if shift, dx != 0 {
                let n = tr.handleXs.count
                selectedDot = min(max((selectedDot ?? (dx > 0 ? -1 : n)) + dx, 0), n - 1)
                return true
            }
            if let dot = selectedDot {
                var e = shown
                if dy != 0 {
                    // a 0–1 lane steps by 0.02 (×5 with ⌥), as held: 2^v
                    if isF || cIdx == FormantTrack.fc { e[a].nudge(at: i, handle: dot, dHz: dy, big: alt, range: range) }
                    else {
                        let p = tr.point(ofHandle: dot)
                        e[a].setHz(at: i, handle: dot, exp2(log2(tr.hz[p]) + Double(dy) * 0.02 * (alt ? 5 : 1)), range: range)
                    }
                }
                let xs = tr.handleXs
                if dx != 0, xs.indices.contains(dot) {
                    let at = l.starts[i] + xs[dot] * tr.durTot
                    if isF {
                        // in time, an F point moves in all three F lanes
                        FormantTrack.movePoint(&e, at: at, to: at + Double(dx) * 0.01 * (alt ? 5 : 1), edited: a)
                        e[a].trajectories[i].fromVoice = false
                    } else {
                        e[a].nudge(at: i, handle: dot, dt: dx, big: alt)
                    }
                }
                commitSet(e, "Nudge formant point", select: e[a].starts[i])
                return true
            }
            if alt, tr.slopeSegment != nil {
                var e = l; e.setSlope(at: i, pow(2, log2(tr.slope) + (dx + dy > 0 ? 0.1 : -0.1)))
                commit(e, "Formant slope")
            }
            return true
        }
    }

    private func commitPending(scale: Double) {
        guard pending.count >= 2 else { return }
        if !isF { commitPendingConsonant(); return }
        var pts = pending
        pending = []
        // an end near a point of any lane (drawn or the voice's own) goes onto it: the lanes share their points' times
        let attach = max(8 * (window.t1 - window.t0) / 600, 0.01)
        let points = FormantLane.merged(document.formantLanes.flatMap(\.pointTimes))
        func snapped(_ t: Double) -> Double {
            guard let p = points.min(by: { abs($0 - t) < abs($1 - t) }), abs(p - t) <= attach else { return t }
            return p
        }
        pts[0].0 = snapped(pts[0].0)
        pts[pts.count - 1].0 = snapped(pts[pts.count - 1].0)
        pts.sort { $0.0 < $1.0 }
        guard pts.last!.0 - pts.first!.0 >= FormantLane.minDuration else { message = "Too short to draw."; return }
        let start = pts.first!.0, dur = pts.last!.0 - start
        let hz = (shape == 0 ? [pts[0].1] : pts.map(\.1)).map { $0 / scale }
        var da: [Double]?
        if shape == 4 || shape == 5 || shape == 6, dur > 0 { da = zip(pts.dropFirst(), pts).map { ($0.0 - $1.0) / dur } }
        let tr = FormantTrajectory(id: shape, hz: hz, durTot: dur, durArray: da)
        // drawn into what is kept (where the voice's own is shown there is silence in the file)
        var kept = document.formantTrack.lanes[lane]
        do {
            try kept.insert(tr, at: start, attach: attach)
            commit(kept, "Draw formant trajectory", select: start)
        } catch {
            message = (error as? EditError).map { "\($0)" } ?? "\(error)"
        }
    }

    /// Drawn points into a consonant lane (values as held, no tract scale), into what is kept there.
    private func commitPendingConsonant() {
        var pts = pending.sorted { $0.0 < $1.0 }
        pending = []
        pts = pts.map { ($0.0, min(max($0.1, range.lowerBound), range.upperBound)) }
        guard pts.last!.0 - pts.first!.0 >= FormantLane.minDuration else { message = "Too short to draw."; return }
        let start = pts.first!.0, dur = pts.last!.0 - start
        let hz = shape == 0 ? [pts[0].1] : pts.map(\.1)
        var da: [Double]?
        if shape == 4 || shape == 5 || shape == 6 { da = zip(pts.dropFirst(), pts).map { ($0.0 - $1.0) / dur } }
        var kept = document.formantTrack.consonant[cIdx]
        do {
            try kept.insert(FormantTrajectory(id: shape, hz: hz, durTot: dur, durArray: da), at: start,
                            attach: max(8 * (window.t1 - window.t0) / 600, 0.01))
            commitConsonant(kept, "Draw", select: start)
        } catch {
            message = (error as? EditError).map { "\($0)" } ?? "\(error)"
        }
    }

    // MARK: At the playhead

    private func atPlayhead(_ shown: [FormantLane], scale: Double) -> some View {
        let t = document.playheadTime
        let here: [(Double, Bool)?] = shown.map { l in
            guard let (i, s) = l.locate(t), let v = l.trajectories[i].value(at: (t - s) / l.trajectories[i].durTot) else { return nil }
            return (v * scale, l.trajectories[i].fromVoice)
        }
        let now: [Double]? = here.allSatisfy({ $0 != nil })
            ? Array(VocalFormants.ordered(here.map { $0!.0 } + [VocalFormants.hzRange.upperBound]).prefix(3)) : nil
        return VStack(alignment: .leading, spacing: 6) {
            if let now {
                VowelMiniChart(f: now, female: document.piece?.model?.instrumentation[safe: document.editingTrack] == .vocalF)
                    .frame(width: 202, height: 140)
                ForEach(0..<3, id: \.self) { q in
                    HStack {
                        Text(Self.laneNames[q]).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Self.colors[q])
                        Text("\(Int(now[q].rounded())) Hz").font(.system(size: 11.5, design: .monospaced))
                        Spacer()
                        Text(here[q]!.1 ? "voice's own" : "drawn").font(.system(size: 10)).foregroundStyle(WebTheme.secondaryText)
                    }
                }
                consonantsHere(t)
            } else {
                consonantsHere(t)
                PanelNote(String(format: "Nothing is sung at the playhead (%.2f s). Move it onto a note to see its vowel.", t))
            }
        }
    }

    /// The consonant lanes' values at t (those drawn there).
    private func consonantsHere(_ t: Double) -> some View {
        let ft = document.formantTrack
        let parts: [String] = (0..<4).compactMap { c in
            guard let x = ft.consonant[c].value(at: t) else { return nil }
            let v = FormantTrack.value(fromInternal: x, consonant: c)
            return "\(Self.laneNames[3 + c]) " + (c == FormantTrack.fc ? "\(Int(v.rounded())) Hz" : String(format: "%.2f", v))
        }
        return Text(parts.isEmpty ? "Consonant lanes: the voice's own" : parts.joined(separator: " · "))
            .font(.system(size: 10.5)).foregroundStyle(WebTheme.secondaryText)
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

/// The lane view in SwiftUI.
struct LaneHost: NSViewRepresentable {
    struct Handlers {
        var select: (Int?) -> Void = { _ in }
        var selectDot: (Int?) -> Void = { _ in }
        var dragPoint: (Int, Int, Double, Double, Bool) -> Void = { _, _, _, _, _ in }
        var dragSlope: (Int, Double, Bool) -> Void = { _, _, _ in }
        var drawClick: (Double, Double) -> Void = { _, _ in }
        var removePending: (Int) -> Void = { _ in }
        var cut: (Int, Double) -> Void = { _, _ in }
        var menu: (Int?, Double, Int?) -> [FormantLaneView.MenuItem] = { _, _, _ in [] }
        var dragEvent: (Int, Double, Bool) -> Void = { _, _, _ in }
        var key: (FormantLaneView.Key) -> Bool = { _ in false }
        var window: (FormantLaneView.Window) -> Void = { _ in }
    }
    var lanes: [FormantLane]
    var active: Int
    var scale: Double
    var selected: Int?
    var selectedDot: Int?
    var pending: [(Double, Double)]
    var drawing: Bool
    var window: FormantLaneView.Window
    var playhead: Double
    var editable: Bool
    var colors: [NSColor]
    var axis: FormantLaneView.Axis
    var events: [VocalEvent]
    var handlers: Handlers

    func makeNSView(context: Context) -> FormantLaneView {
        FormantLaneView()
    }

    func updateNSView(_ v: FormantLaneView, context: Context) {
        if v.colors != colors { v.colors = colors }
        if v.axis != axis { v.axis = axis }
        if v.events != events { v.events = events }
        if v.lanes != lanes { v.lanes = lanes }
        if v.active != active { v.active = active }
        if v.scale != scale { v.scale = scale }
        if v.selected != selected { v.selected = selected }
        if v.selectedDot != selectedDot { v.selectedDot = selectedDot }
        if v.pending.count != pending.count || !zip(v.pending, pending).allSatisfy({ $0.0 == $1.0 && $0.1 == $1.1 }) { v.pending = pending }
        v.drawing = drawing
        if v.window_ != window { v.window_ = window }
        v.playhead = playhead
        v.editable = editable
        let h = handlers
        v.onSelect = h.select; v.onSelectDot = h.selectDot; v.onDragPoint = h.dragPoint; v.onDragSlope = h.dragSlope
        v.onDrawClick = h.drawClick; v.onRemovePending = h.removePending; v.onCut = h.cut; v.onMenu = h.menu
        v.onKey = h.key; v.onWindow = h.window; v.onDragEvent = h.dragEvent
    }
}
