import SwiftUI
import IDTAPCanvas

/// SynthesisControls.vue: one 200-pt box per instrument (name, Sonify, short horizontal
/// sliders), then the right-hand column group of VERTICAL sliders — mixed synth gain,
/// recording gain, pitch shift, region speed, metronome.
struct MixPanel: View {
    @Bindable var document: DocumentSession

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(document.piece?.tracks ?? []) { track in
                instrumentBox(track)
            }
            otherControls
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func instrumentBox(_ track: LoadedTrack) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                Text(track.name).font(WebTheme.font(15))
                HStack(spacing: 6) {
                    Toggle("Show", isOn: Binding(get: { !document.hiddenTracks.contains(track.id) },
                                                 set: { if $0 { document.hiddenTracks.remove(track.id) } else { document.hiddenTracks.insert(track.id) } }))
                    Toggle("Sonify", isOn: Binding(get: { !document.mutedTracks.contains(track.id) },
                                                   set: { if $0 { document.mutedTracks.remove(track.id) } else { document.mutedTracks.insert(track.id) } }))
                }
                .toggleStyle(.checkbox).font(WebTheme.font(11))
            }
            .frame(height: 54)
            Divider().background(Color.white.opacity(0.5))
            VStack(spacing: 6) {
                sliderRow("Volume", value: Binding(get: { document.trackGains[track.id] ?? 1 }, set: { document.setTrackGain(track.id, $0) }))
                if track.hasSecondString {
                    sliderRow("Second", value: Binding(get: { document.secondStringGains[track.id] ?? 1 }, set: { document.setSecondStringGain(track.id, $0) }))
                }
                if track.hasChikari {
                    sliderRow("Chikari", value: Binding(get: { document.chikariGains[track.id] ?? 1 }, set: { document.setChikariGain(track.id, $0) }))
                }
            }
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .frame(width: 210)
        .overlay(Rectangle().frame(width: 1).foregroundStyle(Color.white.opacity(0.5)), alignment: .leading)
    }

    /// The web's controlRow: a 90-pt right-aligned label and a 110-pt slider.
    private func sliderRow(_ label: String, value: Binding<Float>) -> some View {
        HStack(spacing: 8) {
            Text(label).font(WebTheme.font(12)).frame(width: 70, alignment: .trailing)
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0) }), in: 0...1)
                .frame(width: 110)
        }
    }

    private var otherControls: some View {
        HStack(alignment: .top, spacing: 18) {
            if (document.piece?.tracks.count ?? 0) > 1 {
                VerticalSliderColumn(label: "Mixed Synth Gain",
                                     value: Binding(get: { Double(document.masterGain) }, set: { document.masterGain = Float($0) }),
                                     range: 0...1, readout: String(format: "%.2f", document.masterGain))
            }
            VerticalSliderColumn(label: "Recording Gain",
                                 value: Binding(get: { Double(document.recordingGain) }, set: { document.recordingGain = Float($0) }),
                                 range: 0...1, readout: String(format: "%.2f", document.recordingGain))
            VerticalSliderColumn(label: "Pitch Shift",
                                 value: Binding(get: { document.transpositionCents }, set: { document.transpositionCents = $0 }),
                                 range: -200...200,
                                 readout: String(format: "%+.0f¢", document.transpositionCents),
                                 toggle: Binding(get: { document.transpositionCents != 0 },
                                                 set: { if !$0 { document.transpositionCents = 0 } }),
                                 disabled: document.isPlaying)
            VerticalSliderColumn(label: "Region Speed",
                                 value: Binding(get: { log2(document.speed) }, set: { document.speed = pow(2, $0) }),
                                 range: -1...1,
                                 readout: String(format: "%.2f×", document.speed),
                                 toggle: Binding(get: { document.speed != 1 }, set: { if !$0 { document.speed = 1 } }),
                                 disabled: document.isPlaying)
            VerticalSliderColumn(label: "Metronome",
                                 value: Binding(get: { Double(document.metronomeGain) }, set: { document.metronomeGain = Float($0) }),
                                 range: 0...1,
                                 readout: String(format: "%.2f", document.metronomeGain),
                                 toggle: $document.metronomeEnabled)
        }
        .padding(.leading, 18)
        .overlay(Rectangle().frame(width: 1).foregroundStyle(Color.white.opacity(0.5)), alignment: .leading)
    }
}

/// One `sliderCol` from the web: label on top, an optional checkbox, then a VERTICAL slider.
struct VerticalSliderColumn: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var readout: String
    var toggle: Binding<Bool>? = nil
    var disabled = false

    var body: some View {
        VStack(spacing: 4) {
            Text(label).font(WebTheme.font(12)).frame(width: 92).multilineTextAlignment(.center)
            if let toggle {
                Toggle("", isOn: toggle).toggleStyle(.checkbox).labelsHidden().disabled(disabled)
            }
            slider
                .disabled(disabled || (toggle.map { !$0.wrappedValue } ?? false))
            Text(readout).font(.system(size: 11, design: .monospaced)).foregroundStyle(WebTheme.secondaryText)
        }
    }

    @ViewBuilder private var slider: some View {
        #if os(macOS)
        // A rotated SwiftUI Slider draws vertically but takes no clicks on macOS (issue #6), so
        // the vertical slider is AppKit's own.
        VerticalNSSlider(value: $value, range: range)
            .frame(width: 24, height: 104)
        #else
        Slider(value: $value, in: range)
            .frame(width: 104)
            .rotationEffect(.degrees(-90))
            .frame(width: 24, height: 104)
        #endif
    }
}

#if os(macOS)
import AppKit

/// A native vertical NSSlider: continuous while dragging, enabled per SwiftUI's `.disabled`.
struct VerticalNSSlider: NSViewRepresentable {
    @Binding var value: Double
    var range: ClosedRange<Double>

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSlider {
        let s = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                         target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        s.isVertical = true
        s.isContinuous = true
        s.controlSize = .small
        return s
    }

    func updateNSView(_ s: NSSlider, context: Context) {
        context.coordinator.parent = self
        if s.minValue != range.lowerBound { s.minValue = range.lowerBound }
        if s.maxValue != range.upperBound { s.maxValue = range.upperBound }
        if s.doubleValue != value { s.doubleValue = value }
        s.isEnabled = context.environment.isEnabled
    }

    final class Coordinator: NSObject {
        var parent: VerticalNSSlider
        init(_ parent: VerticalNSSlider) { self.parent = parent }
        @objc func changed(_ s: NSSlider) { parent.value = s.doubleValue }
    }
}
#endif

struct DisplayPanel: View {
    @Bindable var document: DocumentSession
    @AppStorage(WheelScrolling.storageKey) private var wheelScrolling = true
    private let colormaps = ["viridis", "magma", "inferno", "plasma", "cividis", "greys"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Display").font(.headline)
            Picker("Playhead", selection: Binding(get: { document.playheadStyle }, set: { document.playheadStyle = $0; document.restartTimerForStyle() })) {
                Text("Block").tag(PlayheadStyle.block)
                Text("Dotted").tag(PlayheadStyle.dotted)
                Text("None").tag(PlayheadStyle.none)
            }
            Toggle("Follow playhead (jumps, never slides)", isOn: $document.followPlayhead)
            Toggle("Time axis in recording time", isOn: $document.showRealTime)
            Divider()
            Picker("Colormap", selection: $document.colormap) {
                ForEach(colormaps, id: \.self) { Text($0.capitalized).tag($0) }
            }
            HStack {
                Text("Intensity")
                Slider(value: $document.intensity, in: 0.2...3)
            }
            Divider()
            Toggle("Spectrogram", isOn: $document.showSpectrogram)
            Toggle("Melograph", isOn: $document.showMelograph)
            Toggle("Wheel scrolling", isOn: $wheelScrolling)
                .tip("Wheel: through time, a quarter view per notch. Shift + wheel: pitch. The view jumps, never slides.")
            Toggle("Sargam lines", isOn: $document.showSargamLines)
            Toggle("Labels", isOn: $document.showLabels)
            Toggle("Phonemes and bols", isOn: $document.showPhonemes)
            Toggle("Meter", isOn: $document.showMeter)
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}


import IDTAPCore

/// Vibrato parameters of the selected trajectory (id 13), v2 per idtap-contract PROP-6. Each
/// change is one undoable edit. The wire is log2 and radians; the panel shows Hz, cents (1 log2 =
/// 1200 c), the offset as a fraction of the larger HALF-extent (±1 is as far as the centre can
/// move, because id13 clamps vertOffset to ±A(x) = ±extent/2; scaling by the full extent, as v1
/// did, left the outer half of the control a dead zone), and the phase as "starts upward".
struct VibratoPanel: View {
    @Bindable var document: DocumentSession
    /// The Ramp toggle is on when the extents differ, or when the user has just turned it on and
    /// not yet moved the End stepper (both extents still equal). Off writes extentEnd = extentStart.
    @State private var rampOn = false

    var body: some View {
        let v = document.selectedTrajectory?.vibObj ?? VibratoObject()
        let ramp = rampOn || v.extentEnd != v.extentStart
        let ref = max(v.extentStart, v.extentEnd) / 2
        VStack(alignment: .leading, spacing: 10) {
            Text("Vibrato").font(.headline)
            row("Rate (Hz)", value: v.rate, range: 1...12, step: 0.1, format: "%.1f") { x in
                document.setVibratoSelected(v.changed { $0.rate = x })
            }
            row(ramp ? "Extent start (c)" : "Extent (c)", value: v.extentStart * 1200, range: 0...200, step: 1, format: "%.0f") { cents in
                document.setVibratoSelected(v.changed { $0.extentStart = cents / 1200; if !ramp { $0.extentEnd = $0.extentStart } })
            }
            Toggle("Ramp", isOn: Binding(get: { ramp }, set: { on in
                rampOn = on
                if !on { document.setVibratoSelected(v.changed { $0.extentEnd = $0.extentStart }) }
            }))
                .toggleStyle(.checkbox)
                .tip("Let the extent change linearly over the trajectory")
            if ramp {
                row("Extent end (c)", value: v.extentEnd * 1200, range: 0...200, step: 1, format: "%.0f") { cents in
                    document.setVibratoSelected(v.changed { $0.extentEnd = cents / 1200 })
                }
            }
            // A stored offset beyond the clamp reads back as ±1.
            row("Offset", value: ref > 0 ? min(1, max(-1, v.vertOffset / ref)) : 0, range: -1...1, step: 0.01, format: "%.2f") { fraction in
                document.setVibratoSelected(v.changed { $0.vertOffset = ref * fraction })
            }
            Toggle("Starts upward", isOn: Binding(get: { Self.startsUpward(v.phase) }, set: { up in
                document.setVibratoSelected(v.changed { $0.phase = up ? .pi : 0 })
            }))
                .toggleStyle(.checkbox)
                .tip("Phase π (up) or 0 (down); a continuous phase from a machine transcription is kept until this is changed")
        }
    }

    /// An arbitrary phase reads as "up" when closer to π than to 0.
    static func startsUpward(_ phase: Double) -> Bool {
        let p = (phase.truncatingRemainder(dividingBy: 2 * .pi) + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
        return p > .pi / 2 && p < 3 * .pi / 2
    }

    private func row(_ label: String, value: Double, range: ClosedRange<Double>, step: Double, format: String, set: @escaping (Double) -> Void) -> some View {
        NumberRow(label: label, value: value, range: range, step: step, format: format, set: set)
    }
}


private extension VibratoObject {
    func changed(_ change: (inout VibratoObject) -> Void) -> VibratoObject {
        var c = self; change(&c); return c
    }
}


/// Meters of the piece: add a tala at the playhead, adjust tempo/start, remove.
struct MeterPanel: View {
    @Bindable var document: DocumentSession
    @State private var tala = "Tintal"
    @State private var tempo: Double = 80
    @State private var repetitions = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Meters").font(.headline)
            HStack {
                Picker("Tala", selection: $tala) {
                    ForEach(Meter.talaPresets.keys.sorted(), id: \.self) { Text($0).tag($0) }
                }
                .frame(width: 160)
                TextField("bpm", value: $tempo, format: .number).frame(width: 60)
                Stepper("× \(repetitions)", value: $repetitions, in: 1...200)
                Button("Add at playhead") { document.addMeter(tala: tala, tempo: tempo, repetitions: repetitions) }
            }
            Divider()
            if document.meters.isEmpty {
                Text("No meters").foregroundStyle(.secondary)
            }
            ForEach(document.meters, id: \.uniqueId) { m in
                HStack {
                    Text("\(m.talaName ?? "meter") \(String(format: "%.1f bpm from %.2f s, %d cycles", m.tempo, m.startTime, m.repetitions))")
                        .font(.caption.monospaced())
                    Spacer()
                    Button("−") { document.editMeter(id: m.uniqueId, "Tempo") { try $0.adjustTempo(max(1, $0.tempo - 1)) } }
                    Button("+") { document.editMeter(id: m.uniqueId, "Tempo") { try $0.adjustTempo($0.tempo + 1) } }
                    Button("Go") { document.seek(to: m.startTime) }
                    Button("Remove") { document.removeMeter(id: m.uniqueId) }
                }
            }
        }
    }
}


/// The analyzer's query engine over the open piece: pick a category and segmentation, run,
/// jump to matches.
struct AnalyzePanel: View {
    @Bindable var document: DocumentSession
    @State private var category: QueryCategory = .trajectoryID
    @State private var designator: QueryDesignator = .includes
    @State private var segmentation: QuerySegmentation = .phrase
    @State private var trajectoryID = 1
    @State private var text = ""
    @State private var minDur = 0.0
    @State private var maxDur = 60.0

    private var textCategories: Set<QueryCategory> {
        [.vowel, .startingConsonant, .endingConsonant, .anyConsonant, .sectionTopLevel, .alapSection, .compType,
         .compSecTempo, .tala, .phraseType, .elaborationType, .vocalArtType, .instArtType, .incidental]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Analyze").font(.headline)
            Picker("Category", selection: $category) {
                ForEach(QueryCategory.allCases.filter { $0 != .pitch && $0 != .pitchSequenceStrict && $0 != .pitchSequenceLoose && $0 != .trajSequenceStrict && $0 != .trajSequenceLoose }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Designator", selection: $designator) {
                ForEach(QueryDesignator.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Segment by", selection: $segmentation) {
                Text("phrase").tag(QuerySegmentation.phrase)
                Text("group").tag(QuerySegmentation.group)
            }
            if category == .trajectoryID {
                Picker("Trajectory", selection: $trajectoryID) {
                    ForEach(Array(Trajectory.names.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                }
            } else if textCategories.contains(category) {
                TextField("Value", text: $text)
            }
            HStack {
                Text("Duration")
                TextField("min", value: $minDur, format: .number).frame(width: 60)
                Text("–")
                TextField("max", value: $maxDur, format: .number).frame(width: 60)
                Spacer()
                Button("Run") { run() }
            }
            if let m = document.queryMessage { Text(m).foregroundStyle(.secondary) }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(document.queryAnswers.enumerated()), id: \.offset) { _, a in
                        HStack {
                            Text(a.title).font(.caption)
                            Text(String(format: "%.2f–%.2f s", a.startTime, a.endTime)).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            Button("Go") { document.seek(to: a.startTime) }
                            Button("Loop") { document.loopStart = a.startTime; document.loopEnd = a.endTime; document.loopEnabled = true }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
        }
    }

    private func run() {
        var o = QueryOptions()
        o.category = category; o.designator = designator; o.segmentation = segmentation
        o.minDur = minDur; o.maxDur = maxDur
        switch category {
        case .trajectoryID: o.trajectoryID = trajectoryID
        case .vowel: o.vowel = text
        case .startingConsonant, .endingConsonant, .anyConsonant: o.consonant = text
        case .sectionTopLevel: o.sectionTopLevel = text
        case .alapSection: o.alapSection = text
        case .compType: o.compType = text
        case .compSecTempo: o.compSecTempo = text
        case .tala: o.tala = text
        case .phraseType: o.phraseType = text
        case .elaborationType: o.elaborationType = text
        case .vocalArtType: o.vocalArtType = text
        case .instArtType: o.instArtType = text
        case .incidental: o.incidental = text
        default: break
        }
        document.runQuery(o)
    }
}


/// Labels of the phrase and section under the playhead (PhraseLabelEditor / SectionLabelEditor).
struct LabelsPanel: View {
    @Bindable var document: DocumentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let i = document.currentPhraseIdx, let phrase = document.currentPhrase {
                Text("Phrase \(i + 1)").font(.headline)
                ForEach(PhraseCategoryGroup.allCases, id: \.self) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        FlowRow(items: group.keys) { key in
                            Toggle(key, isOn: Binding(get: { phrase.phraseCategory(group, key) },
                                                      set: { document.setPhraseCategory(group, key, $0) }))
                                .toggleStyle(.checkbox).font(.caption)
                        }
                    }
                }
                HStack {
                    Text("Ad hoc").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(phrase.adHocCategorizationGrid.enumerated()), id: \.offset) { idx, value in
                        TextField("label", text: Binding(get: { value }, set: { document.setAdHocPhraseCategory(index: idx, $0) }))
                            .frame(width: 120)
                    }
                }
                Divider()
            } else {
                Text("No phrase under the playhead").foregroundStyle(.secondary)
            }
            if let s = document.currentSectionIdx {
                Text("Section \(s + 1)").font(.headline)
                let cat = document.currentSectionCategorization ?? [:]
                let top = cat["Top Level"]?.stringValue ?? "None"
                Picker("Top level", selection: Binding(get: { top }, set: { document.setSectionTopLevel($0) })) {
                    ForEach(DocumentSession.sectionTopLevels, id: \.self) { Text($0).tag($0) }
                }
                ForEach(Piece.sectionChoiceGroups, id: \.self) { group in
                    let choices = (Piece.initSecCategorization()[group]?.objectValue ?? [:]).keys.sorted()
                    let current = (cat[group]?.objectValue ?? [:]).first { $0.value.boolValue == true }?.key ?? ""
                    Picker(group, selection: Binding(get: { current }, set: { document.setSectionChoice(group: group, choice: $0) })) {
                        Text("—").tag("")
                        ForEach(choices, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
        }
    }
}

/// A wrapping row of small views (checkbox grids).
struct FlowRow<Item: Hashable, Content: View>: View {
    var items: [Item]
    @ViewBuilder var content: (Item) -> Content
    var body: some View {
        let columns = [GridItem(.adaptive(minimum: 140), alignment: .leading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 2) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}


/// Assemblages: named collections of phrases arranged in strands (AssemblageEditor.vue).
struct AssemblagePanel: View {
    @Bindable var document: DocumentSession
    @State private var newName = "Assemblage"
    @State private var newStrand = "Strand"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Assemblages").font(.headline)
                Spacer()
                TextField("Name", text: $newName).frame(width: 140)
                Button("New") { document.createAssemblage(name: newName) }
            }
            if document.assemblages.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            Picker("Assemblage", selection: Binding(get: { document.selectedAssemblageID ?? "" }, set: { document.selectedAssemblageID = $0.isEmpty ? nil : $0 })) {
                Text("—").tag("")
                ForEach(document.assemblages, id: \.id) { Text($0.name).tag($0.id) }
            }
            if let a = document.selectedAssemblage, let piece = document.piece?.model {
                HStack {
                    Button("Add phrase under playhead (loose)") { document.addCurrentPhrase(to: a.id, strandId: nil) }
                    Spacer()
                    Button("Delete assemblage", role: .destructive) { document.deleteAssemblage(id: a.id) }
                }
                HStack {
                    TextField("Strand label", text: $newStrand).frame(width: 140)
                    Button("Add strand") { document.addStrand(to: a.id, label: newStrand) }
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        strandSection(a, strand: nil, title: "Loose", phrases: a.loosePhrases(in: piece))
                        ForEach(a.strands, id: \.id) { st in
                            strandSection(a, strand: st, title: st.label, phrases: a.phrases(ofStrand: st.id, in: piece))
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
    }

    @ViewBuilder
    private func strandSection(_ a: Assemblage, strand: Strand?, title: String, phrases: [Phrase]) -> some View {
        HStack {
            Text(title).font(.caption.weight(.semibold))
            if let st = strand {
                Button("Add phrase here") { document.addCurrentPhrase(to: a.id, strandId: st.id) }.font(.caption)
                Button("Remove strand") { document.removeStrand(from: a.id, strandId: st.id) }.font(.caption)
            }
        }
        ForEach(phrases, id: \.uniqueId) { ph in
            HStack {
                Button(document.phraseTitle(ph.uniqueId)) { document.seekToPhrase(ph.uniqueId) }.buttonStyle(.plain).font(.caption)
                Text(String(format: "%.1f s", ph.startTime ?? 0)).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Menu("Move to") {
                    Button("Loose") { document.movePhrase(in: a.id, phraseId: ph.uniqueId, toStrand: nil) }
                    ForEach(a.strands, id: \.id) { st in Button(st.label) { document.movePhrase(in: a.id, phraseId: ph.uniqueId, toStrand: st.id) } }
                }.frame(width: 110)
                Button("Remove") { document.removePhrase(from: a.id, phraseId: ph.uniqueId) }.font(.caption)
            }
            .padding(.leading, 12)
        }
    }
}
