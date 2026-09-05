import SwiftUI
import IDTAPCanvas

struct MixPanel: View {
    @Bindable var document: DocumentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mix").font(.headline)
            gainRow("Recording", value: Binding(get: { document.recordingGain }, set: { document.recordingGain = $0 }))
            gainRow("Master", value: Binding(get: { document.masterGain }, set: { document.masterGain = $0 }))
            Divider()
            ForEach(document.piece?.tracks ?? []) { track in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(track.id + 1). \(track.name)").font(.subheadline.weight(.medium))
                        Spacer()
                        Toggle("Show", isOn: Binding(get: { !document.hiddenTracks.contains(track.id) },
                                                     set: { if $0 { document.hiddenTracks.remove(track.id) } else { document.hiddenTracks.insert(track.id) } }))
                        Toggle("Sound", isOn: Binding(get: { !document.mutedTracks.contains(track.id) },
                                                      set: { if $0 { document.mutedTracks.remove(track.id) } else { document.mutedTracks.insert(track.id) } }))
                    }
                    .toggleStyle(.checkbox)
                    gainRow("Main", value: Binding(get: { document.trackGains[track.id] ?? 1 }, set: { document.setTrackGain(track.id, $0) }))
                    if track.hasSecondString {
                        gainRow("Second string", value: Binding(get: { document.secondStringGains[track.id] ?? 1 }, set: { document.setSecondStringGain(track.id, $0) }))
                    }
                    if track.hasChikari {
                        gainRow("Chikari", value: Binding(get: { document.chikariGains[track.id] ?? 1 }, set: { document.setChikariGain(track.id, $0) }))
                    }
                }
            }
            Divider()
            Text("Tuning").font(.subheadline.weight(.medium))
            if let tones = document.piece?.score.tuningTones, !tones.isEmpty {
                ForEach(Array(tones.enumerated()), id: \.offset) { i, tone in
                    HStack {
                        Text(tone.label).frame(width: 28, alignment: .leading)
                        Text(String(format: "%.1f Hz", tone.frequency)).font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        Slider(value: Binding(get: { Double(document.tuningGains[safe: i] ?? 0) }, set: { document.setTuningGain(i, Float($0)) }), in: 0...1)
                    }
                }
            } else {
                Text("No tuning tones").foregroundStyle(.secondary)
            }
        }
    }

    private func gainRow(_ label: String, value: Binding<Float>) -> some View {
        HStack {
            Text(label).frame(width: 100, alignment: .leading)
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0) }), in: 0...1.5)
            Text(String(format: "%.2f", value.wrappedValue)).font(.caption.monospaced()).frame(width: 36)
        }
    }
}

struct DisplayPanel: View {
    @Bindable var document: DocumentSession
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

/// Vibrato parameters of the selected trajectory (id 13). Each change is one undoable edit.
struct VibratoPanel: View {
    @Bindable var document: DocumentSession

    var body: some View {
        let v = document.selectedTrajectory?.vibObj ?? VibratoObject()
        VStack(alignment: .leading, spacing: 10) {
            Text("Vibrato").font(.headline)
            row("Periods", value: v.periods, range: 1...40, step: 1) { document.setVibratoSelected(VibratoObject(periods: $0, vertOffset: v.vertOffset, initUp: v.initUp, extent: v.extent)) }
            row("Extent (log2)", value: v.extent, range: 0...0.5, step: 0.005) { document.setVibratoSelected(VibratoObject(periods: v.periods, vertOffset: v.vertOffset, initUp: v.initUp, extent: $0)) }
            row("Offset (log2)", value: v.vertOffset, range: -0.25...0.25, step: 0.005) { document.setVibratoSelected(VibratoObject(periods: v.periods, vertOffset: $0, initUp: v.initUp, extent: v.extent)) }
            Toggle("Starts upward", isOn: Binding(get: { v.initUp }, set: { document.setVibratoSelected(VibratoObject(periods: v.periods, vertOffset: v.vertOffset, initUp: $0, extent: v.extent)) }))
                .toggleStyle(.checkbox)
        }
    }

    private func row(_ label: String, value: Double, range: ClosedRange<Double>, step: Double, set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(label).frame(width: 100, alignment: .leading)
            Stepper(value: Binding(get: { value }, set: set), in: range, step: step) {
                Text(String(format: step >= 1 ? "%.0f" : "%.3f", value)).font(.caption.monospaced()).frame(width: 60, alignment: .trailing)
            }
        }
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
