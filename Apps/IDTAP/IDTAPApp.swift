import IDTAPAPI
import SwiftUI
import IDTAPCore
import IDTAPCanvas

// IDTAP — native shell. Motion policy: nothing translates smoothly. The root disables SwiftUI's
// implicit animations for the whole tree; views that need a fade opt in explicitly with an
// opacity-only transaction.

@main
struct IDTAPApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("IDTAP") {
            RootView()
                .environment(model)
                .transaction { $0.animation = nil }
                .frame(minWidth: 1180, minHeight: 720)
        }
        #if os(macOS)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .saveItem) {
                Button("Save") { Task { await model.document?.save() } }
                    .keyboardShortcut("s", modifiers: [.command])
                    .disabled(!(model.document?.canSave ?? false))
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.document?.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!(model.document?.canUndo ?? false))
                Button("Redo") { model.document?.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!(model.document?.canRedo ?? false))
            }
            CommandGroup(replacing: .pasteboard) {
                Button("Copy") { model.document?.copySelection() }
                    .keyboardShortcut("c", modifiers: [.command])
                    .disabled(model.document?.selection.isEmpty ?? true)
                Button("Paste at Playhead") { model.document?.pasteAtPlayhead() }
                    .keyboardShortcut("v", modifiers: [.command])
                    .disabled(model.document?.clipboard == nil)
            }
            CommandMenu("Edit Transcription") {
                Button("Commit Drawn Points") { model.document?.commitPendingPoints() }
                    .keyboardShortcut(.return, modifiers: [])
                    .disabled((model.document?.pendingPoints.count ?? 0) < 2)
                Divider()
                Button("Delete Selected") { model.document?.deleteSelection() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(model.document?.selection.isEmpty ?? true)
                Divider()
                Button("Insert Silence Left") { model.document?.insertSilent(left: true) }
                Button("Insert Silence Right") { model.document?.insertSilent(left: false) }
                Button("Insert Fixed Left") { model.document?.insertFixed(left: true) }
                Button("Insert Fixed Right") { model.document?.insertFixed(left: false) }
                Divider()
                Button("Slope Up (⌥→ / ⌥↑ with a trajectory)") { model.document?.nudgeSelectedSlope(up: true) }
                Button("Slope Down (⌥← / ⌥↓ with a trajectory)") { model.document?.nudgeSelectedSlope(up: false) }
                Divider()
                Button("Next Trajectory / Phrase") { model.document?.tabKey(backwards: false) }
                    .keyboardShortcut(.tab, modifiers: [])
                    .disabled(model.document == nil)
                Button("Previous Trajectory / Phrase") { model.document?.tabKey(backwards: true) }
                    .keyboardShortcut(.tab, modifiers: [.shift])
                    .disabled(model.document == nil)
                Divider()
                Button("Clear Selection / Points") { model.document?.selection = []; model.document?.clearPendingPoints() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            CommandMenu("Transport") {
                Button(model.document?.isPlaying == true ? "Pause" : "Play") { model.document?.togglePlay() }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(model.document == nil)
                Button("Back 15 s") { model.document?.nudge(by: -15) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Forward 15 s") { model.document?.nudge(by: 15) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Previous Phrase") { model.document?.goToPreviousPhrase() }
                    .keyboardShortcut(.upArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Next Phrase") { model.document?.goToNextPhrase() }
                    .keyboardShortcut(.downArrow, modifiers: [.command])
                    .disabled(model.document == nil)
                Divider()
                Button("Left (scroll · nudge dot · ⌥ slope)") { model.document?.arrowKey(.left) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(model.document == nil)
                Button("Right (scroll · nudge dot · ⌥ slope)") { model.document?.arrowKey(.right) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(model.document == nil)
                Button("Up (scroll · nudge dot · ⌥ slope)") { model.document?.arrowKey(.up) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .disabled(model.document == nil)
                Button("Down (scroll · nudge dot · ⌥ slope)") { model.document?.arrowKey(.down) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .disabled(model.document == nil)
                Button("⌥ Left: nudge ×5 / slope down") { model.document?.arrowKey(.left, alted: true) }
                    .keyboardShortcut(.leftArrow, modifiers: [.option])
                Button("⌥ Right: nudge ×5 / slope up") { model.document?.arrowKey(.right, alted: true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.option])
                Button("⌥ Up: nudge ×5 / slope up") { model.document?.arrowKey(.up, alted: true) }
                    .keyboardShortcut(.upArrow, modifiers: [.option])
                Button("⌥ Down: nudge ×5 / slope down") { model.document?.arrowKey(.down, alted: true) }
                    .keyboardShortcut(.downArrow, modifiers: [.option])
                Button("Select Previous Dot") { model.document?.arrowKey(.left, shifted: true) }
                    .keyboardShortcut(.leftArrow, modifiers: [.shift])
                Button("Select Next Dot") { model.document?.arrowKey(.right, shifted: true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.shift])
                Button("Snap Up to Raga Degree") { model.document?.arrowKey(.up, sargam: true) }
                    .keyboardShortcut(.upArrow, modifiers: [.shift])
                Button("Snap Down to Raga Degree") { model.document?.arrowKey(.down, sargam: true) }
                    .keyboardShortcut(.downArrow, modifiers: [.shift])
                Button("Scroll Left Half a View") { model.document?.scrollView(byFraction: -0.5) }
                    .keyboardShortcut("[", modifiers: [])
                    .disabled(model.document == nil)
                Button("Scroll Right Half a View") { model.document?.scrollView(byFraction: 0.5) }
                    .keyboardShortcut("]", modifiers: [])
                    .disabled(model.document == nil)
                Button("Zoom In") { model.document?.zoom(by: 1.5) }
                    .keyboardShortcut("=", modifiers: [.command])
                    .disabled(model.document == nil)
                Button("Zoom Out") { model.document?.zoom(by: 1 / 1.5) }
                    .keyboardShortcut("-", modifiers: [.command])
                    .disabled(model.document == nil)
            }
        }
        #endif
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let doc = model.document {
                EditorScreen(document: doc)
            } else {
                LibraryView()
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.lastError != nil },
            set: { if !$0 { model.lastError = nil } }
        )) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        .task {
            // Shell verification controls, via environment (AppKit parses argv itself and swallows
            // some flag combinations): IDTAP_DEMO=1 | IDTAP_PIECE=path, IDTAP_PLAY=1,
            // IDTAP_SPEED=0.5, IDTAP_RECORDING=path, IDTAP_EXIT_AFTER=seconds, IDTAP_RENDER=out.wav.
            let env = ProcessInfo.processInfo.environment
            func log(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
            if let out = env["IDTAP_RENDER"] {
                DemoRender.write(to: URL(fileURLWithPath: out), seconds: 24)
                exit(0)
            }
            var summary = DemoPiece.summary
            if env["IDTAP_LIST"] != nil || env["IDTAP_OPEN"] != nil {
                // Use the stored session: list the library, optionally open one by id and report.
                await model.restoreSession()
                guard model.user != nil else { log("demo: not signed in"); exit(2) }
                await model.refreshLibrary()
                if env["IDTAP_LIST"] != nil {
                    for t in model.library.prefix(400) { log("list: \(t.id)  \(t.title)  [\(t.instrumentation.joined(separator: ","))] audio=\(t.audioID ?? "-") edit=\(t.canEdit)") }
                    exit(0)
                }
                guard let id = env["IDTAP_OPEN"], let s = model.library.first(where: { $0.id == id }) else { log("demo: id not in library"); exit(2) }
                summary = s
            } else if let path = env["IDTAP_PIECE"] {
                // A raw transcription document, or a contract fixture wrapping one in `pieceJson`.
                let url = URL(fileURLWithPath: path)
                guard var data = try? Data(contentsOf: url) else { log("demo: cannot read \(url.path)"); exit(2) }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let inner = obj["pieceJson"], let unwrapped = try? JSONSerialization.data(withJSONObject: inner) {
                    data = unwrapped
                }
                let id = "local:" + url.lastPathComponent
                (model.client as? DemoAwareClient)?.localDocuments[id] = data
                // A real document names its recording and raga; the media and rule routes are
                // public, so the normal open path fetches them without a sign-in.
                let doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let audioID = env["IDTAP_NO_MEDIA"] == nil ? doc?["audioID"] as? String : nil
                let ragaName = (doc?["raga"] as? [String: Any])?["name"] as? String
                summary = TranscriptionSummary(id: id, title: (doc?["title"] as? String) ?? url.lastPathComponent,
                                               audioID: audioID, instrumentation: [],
                                               ragaName: ragaName, userID: nil, dateModified: nil, canEdit: false)
            } else if env["IDTAP_DEMO"] == nil && env["IDTAP_OPEN"] == nil { return }
            log("demo: opening \(summary.title)")
            await model.open(summary)
            guard let doc = model.document else { log("demo: open failed: \(model.lastError ?? "?")"); exit(2) }
            log("demo: status=\(doc.status) ready=\(doc.isReady)")
            if let p = doc.piece, let m = p.model {
                let counts = m.phraseGrid.enumerated().map { t, phrases in "track\(t): \(phrases.count) phrases, \(phrases.reduce(0) { $0 + $1.trajectoryGrid[0].count }) trajs on string 0" }
                log("demo: model \(counts.joined(separator: "; ")); durTot=\(m.durTot ?? -1) raga=\(m.raga.name) fund=\(m.raga.fundamental) excerpt=\(String(describing: m.excerptRange))")
                let pts = p.display.trajectories.filter { !$0.isSilent }.prefix(3).map { "\($0.id.prefix(6)) \($0.points.count)pts t=\($0.points.first?.t ?? -1)..\($0.points.last?.t ?? -1) lf=\($0.points.first?.lf ?? -1)" }
                log("demo: first display trajs: \(pts)")
                log("demo: viewport \(doc.viewport.timeStart)-\(doc.viewport.timeEnd) lf \(doc.viewport.logFreqMin)-\(doc.viewport.logFreqMax); spectrogram=\(doc.spectrogram.map { "\($0.rows)x\($0.cols) dur \($0.duration)" } ?? "none") melograph chunks=\(doc.melograph?.chunks.count ?? -1)")
            }
            if let p = doc.piece {
                log("demo: piece '\(p.title)' dur=\(p.duration) fund=\(p.fundamental) tracks=\(p.tracks.map { $0.name }) trajs=\(p.display.trajectories.count) markers=\(p.display.markers.count) segments=\(p.score.tracks.map { $0.strings.map { $0.segments.count } }) pulses=\(p.score.meterPulses.count) tuning=\(p.score.tuningTones.map { $0.label })")
            }
            if let rec = env["IDTAP_RECORDING"] {
                do {
                    try await doc.attachRecording(url: URL(fileURLWithPath: rec))
                    log("demo: recording attached, \(doc.recordingDuration ?? -1) s")
                } catch { log("demo: recording failed: \(error)") }
            }
            if env["IDTAP_EDIT_TEST"] != nil, let first = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                @MainActor func sounding() -> Int { doc.piece?.display.trajectories.filter { !$0.isSilent }.count ?? 0 }
                let n0 = sounding()
                doc.selectTrajectory(first.id, extend: false)
                doc.deleteSelection()
                let n1 = sounding()
                doc.undo()
                let n2 = sounding()
                doc.redo()
                let n3 = sounding()
                doc.undo()
                if let second = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(second.id, extend: false)
                    doc.insertSilent(left: false)
                }
                let n4 = sounding()
                let p0 = doc.piece?.model?.phraseGrid.first?.count ?? 0
                let mid = (doc.piece?.duration ?? 2) / 2
                doc.editMode = .phraseDivisions
                doc.backgroundClick(time: mid, logFreq: 8)
                let p1 = doc.piece?.model?.phraseGrid.first?.count ?? 0
                if let m = doc.piece?.display.markers.filter({ $0.kind == .phraseDivision }).min(by: { abs($0.time - mid) < abs($1.time - mid) }) {
                    doc.markerClick(m)
                }
                let p2 = doc.piece?.model?.phraseGrid.first?.count ?? 0
                if let victim = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(victim.id, extend: false)
                    doc.deleteSelection()   // leaves a silence of its length to draw into
                }
                if let m = doc.piece?.model {
                    // find a silence on track 0 and draw a bend inside it, then copy the new one and paste it into another silence
                    var silences: [(Double, Double)] = []
                    for (pi, ph) in m.phraseGrid[0].enumerated() {
                        for (ti, tr) in ph.trajectoryGrid[0].enumerated() where tr.id == 12 {
                            let st = m.absoluteStart(of: TrajectoryLocation(track: 0, phraseIdx: pi, stringIdx: 0, trajIdx: ti))
                            silences.append((st, st + tr.durTot))
                        }
                    }
                    if let sil = silences.first(where: { $0.1 - $0.0 > 0.3 }) {
                        doc.editMode = .draw
                        doc.drawShapeID = 1
                        doc.backgroundClick(time: sil.0 + 0.05, logFreq: log2(246.0))
                        doc.backgroundClick(time: sil.1 - 0.05, logFreq: log2(246.0 * 1.5))
                        let before = sounding()
                        doc.commitPendingPoints()
                        let after = sounding()
                        doc.copySelection()
                        var pasteResult = "n/a"
                        if let other = silences.first(where: { $0.1 - $0.0 > 0.3 && $0 != sil }) {
                            doc.playheadTime = other.0 + 0.02
                            doc.pasteAtPlayhead()
                            pasteResult = "\(sounding())"
                        }
                        log("demo: draw silence=\(sil) sounding before=\(before) after=\(after) msg=\(doc.lastEditMessage ?? "-") pasteSounding=\(pasteResult)")
                        doc.editMode = .select
                    } else { log("demo: draw skipped, no silence ≥ 0.3 s (\(silences))") }
                }
                let m0 = doc.meters.count
                doc.addMeter(tala: "Tintal", tempo: 90, repetitions: 2, startTime: 0.5)
                let pulses0 = doc.piece?.score.meterPulses.count ?? -1
                if let id = doc.meters.first?.uniqueId {
                    doc.editMeter(id: id, "Tempo") { try $0.adjustTempo($0.tempo + 10) }
                    doc.editMeter(id: id, "Grow") { try $0.growCycle() }
                }
                let pulses1 = doc.piece?.score.meterPulses.count ?? -1
                let tempo1 = doc.meters.first?.tempo ?? -1
                if let m = doc.meters.first, m.allPulses.count > 2 {
                    doc.editMode = .meter
                    doc.playheadTime = m.startTime + 0.01
                    let h = doc.dragHandles[1]
                    doc.endHandleDrag(h, time: h.time + 0.05, logFreq: h.logFreq)
                    let moved = doc.meters.first?.allPulses[1].realTime ?? -1
                    log("demo: pulse drag from \(h.time) to \(moved) msg=\(doc.lastEditMessage ?? "-")")
                    doc.editMode = .select
                }
                doc.playheadTime = 0.1
                doc.setPhraseCategory(.phrase, "Mukra", true)
                doc.setSectionTopLevel("Alap")
                doc.setSectionChoice(group: "Alap", choice: "Jor")
                let mukra = doc.currentPhrase?.phraseCategory(.phrase, "Mukra") ?? false
                let top = doc.currentSectionCategorization?["Top Level"]?.stringValue ?? "?"
                let jor = doc.currentSectionCategorization?["Alap"]?.objectValue?["Jor"]?.boolValue ?? false
                log("demo: labels mukra=\(mukra) top=\(top) jor=\(jor) msg=\(doc.lastEditMessage ?? "-")")
                let f0 = doc.piece?.fundamental ?? 0
                let t0 = doc.piece?.score.tuningTones[safe: 1]?.frequency ?? 0
                doc.setSaFrequency(250)
                doc.setCentsDeviation(at: 1, 20)
                let f1 = doc.piece?.fundamental ?? 0
                let t1 = doc.piece?.score.tuningTones[safe: 1]?.frequency ?? 0
                let firstLF = doc.piece?.display.trajectories.first(where: { !$0.isSilent })?.points.first?.lf ?? 0
                log("demo: tuning Sa \(f0)→\(f1) degree1 \(t0)→\(t1) Hz (expect ×\(250/f0)×2^(20/1200)) firstTrajLF=\(firstLF) msg=\(doc.lastEditMessage ?? "-")")
                doc.createAssemblage(name: "Test")
                if let aid = doc.selectedAssemblageID {
                    doc.addStrand(to: aid, label: "S1")
                    doc.addCurrentPhrase(to: aid, strandId: nil)
                    let sid = doc.selectedAssemblage?.strands.first?.id
                    if let pid = doc.currentPhrase?.uniqueId { doc.movePhrase(in: aid, phraseId: pid, toStrand: sid) }
                    let a = doc.selectedAssemblage
                    log("demo: assemblage strands=\(a?.strands.count ?? -1) inStrand=\(a?.strands.first?.phraseIDs.count ?? -1) loose=\(a?.loosePhraseIDs.count ?? -1) msg=\(doc.lastEditMessage ?? "-")")
                }
                var qo = QueryOptions(); qo.category = .trajectoryID; qo.trajectoryID = 1; qo.segmentation = .phrase
                doc.runQuery(qo)
                log("demo: query bends by phrase → \(doc.queryAnswers.map { $0.title })  \(doc.queryMessage ?? "")")
                if let id = doc.meters.first?.uniqueId { doc.removeMeter(id: id) }
                log("demo: meters before=\(m0) afterAdd pulses=\(pulses0) afterTempo+Grow tempo=\(tempo1) pulses=\(pulses1) afterRemove=\(doc.meters.count) msg=\(doc.lastEditMessage ?? "-")")
                doc.editMode = .chikaris
                doc.backgroundClick(time: mid, logFreq: 8)
                let ch1 = doc.piece?.model?.allDisplayChikaris(track: 0).count ?? -1
                doc.removeChikari(near: mid)
                let ch2 = doc.piece?.model?.allDisplayChikaris(track: 0).count ?? -1
                doc.editMode = .select
                if let first = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(first.id, extend: false)
                    doc.retypeSelected(to: 13)
                    let newId = doc.piece?.model.flatMap { m in m.location(ofTrajectory: first.id).flatMap { m.trajectory(at: $0)?.id } } ?? -1
                    log("demo: retype first → id \(newId) msg=\(doc.lastEditMessage ?? "-"); chikaris afterInsert=\(ch1) afterRemove=\(ch2)")
                }
                log("demo: phrases before=\(p0) afterInsert=\(p1) afterDelete=\(p2) msg=\(doc.lastEditMessage ?? "-")")
                if let third = doc.piece?.display.trajectories.first(where: { !$0.isSilent }) {
                    doc.selectTrajectory(third.id, extend: false)
                    if let h = doc.dragHandles.last {
                        doc.endHandleDrag(h, time: h.time - 0.05, logFreq: h.logFreq + 0.1)
                        let moved = doc.dragHandles.last
                        doc.selectedDot = doc.dragHandles.count - 1
                        doc.arrowKey(.up, sargam: true)
                        let snapped = doc.dragHandles.last?.logFreq ?? -1
                        doc.arrowKey(.left, alted: true)
                        log("demo: nudge sargam-up lf=\(snapped) then left×5 t=\(doc.dragHandles.last?.time ?? -1)")
                        log("demo: drag handles=\(doc.dragHandles.count) last before t=\(h.time) lf=\(h.logFreq) after t=\(moved?.time ?? -1) lf=\(moved?.logFreq ?? -1) msg=\(doc.lastEditMessage ?? "-")")
                    }
                }
                log("demo: edit trajs before=\(n0) afterDelete=\(n1) afterUndo=\(n2) afterRedo=\(n3) afterInsertSilent(total=\(doc.piece?.display.trajectories.count ?? 0))=\(n4) msg=\(doc.lastEditMessage ?? "-") dirty=\(doc.isDirty)")
            }
            if let sp = env["IDTAP_SPEED"].flatMap(Double.init) { doc.speed = sp }
            if env["IDTAP_PLAY"] != nil { doc.togglePlay() }
            // IDTAP_SNAPSHOT=path writes a PNG of the window after `IDTAP_SNAPSHOT_DELAY`
            // seconds (default 3), through the real view hierarchy, and exits.
            if let out = env["IDTAP_SNAPSHOT"] {
                #if canImport(AppKit)
                try? await Task.sleep(for: .seconds(Double(env["IDTAP_SNAPSHOT_DELAY"] ?? "") ?? 3))
                await MainActor.run {
                    guard let window = NSApplication.shared.windows.first(where: { $0.contentView != nil }),
                          let view = window.contentView,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                        log("snapshot: no window"); exit(2)
                    }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    // cacheDisplay paints a CAMetalLayer black; paste each timeline's own picture.
                    if let g = NSGraphicsContext(bitmapImageRep: rep) {
                        func timelines(_ v: NSView) -> [IDTAPCanvas.TimelineView] {
                            (v as? IDTAPCanvas.TimelineView).map { [$0] } ?? v.subviews.flatMap(timelines)
                        }
                        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
                        for tv in timelines(view) {
                            guard let img = tv.snapshotImage(scale: scale) else { continue }
                            let r = tv.convert(tv.bounds, to: view)
                            // The rep's context is in points with a bottom-left origin.
                            let y = view.isFlipped ? view.bounds.height - r.maxY : r.minY
                            g.cgContext.draw(img, in: CGRect(x: r.minX, y: y, width: r.width, height: r.height))
                        }
                        g.flushGraphics()
                    }
                    guard let data = rep.representation(using: .png, properties: [:]) else { log("snapshot: no png"); exit(2) }
                    try? data.write(to: URL(fileURLWithPath: out))
                    log("snapshot: wrote \(out) \(rep.pixelsWide)x\(rep.pixelsHigh)")
                }
                exit(0)
                #endif
            }
            if let secs = env["IDTAP_EXIT_AFTER"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(secs))
                log("demo: t=\(doc.engineTime) playhead=\(doc.playheadTime) playing=\(doc.isPlaying) viewport=\(doc.viewport.timeStart)-\(doc.viewport.timeEnd)")
                exit(doc.isReady ? 0 : 3)
            }
        }
    }
}
