#if os(macOS)
import SwiftUI
import IDTAPCore
import AppKit
import UniformTypeIdentifiers

/// Window ▸ Analyzer (#20), in the Mac look: the analysis types in a sidebar, the controls in a
/// column beside the results, which follow the transcription in front.
struct AnalyzerView: View {
    static let windowID = "analyzer"
    let app: AppModel
    @Bindable var model = AnalyzerModel.shared
    @State private var naming = false
    @State private var saveName = ""

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.kind }, set: { if let k = $0, k.isBuilt { model.kind = k } })) {
                ForEach(AnalyzerModel.Kind.allCases) { k in
                    HStack {
                        Label(k.rawValue, systemImage: k.symbol)
                        Spacer()
                        if !k.isBuilt { Text("Soon").font(.caption2).foregroundStyle(.tertiary) }
                    }
                    .foregroundStyle(k.isBuilt ? .primary : .secondary)
                    .tag(k)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            if model.piece == nil {
                ContentUnavailableView("No transcription", systemImage: "waveform.path",
                                       description: Text("Open a transcription in the editor; the Analyzer follows the one in front."))
            } else {
                HSplitView {
                    QueryControlsColumn(model: model, naming: $naming, saveName: $saveName)
                        .frame(minWidth: 300, idealWidth: 330, maxWidth: 420)
                    QueryResults(model: model)
                        .frame(minWidth: 380)
                }
            }
        }
        .navigationTitle(model.document?.displayTitle ?? "Analyzer")
        .navigationSubtitle(model.kind.rawValue)
        .toolbar {
            if model.trackCount > 1, let doc = model.document {
                ToolbarItem {
                    Picker("Track", selection: $model.track) {
                        ForEach(0..<model.trackCount, id: \.self) { Text(doc.trackLabel($0)).tag($0) }
                    }
                    .help("The track to search")
                }
            }
            ToolbarItem {
                Button { model.run() } label: { Label("Search", systemImage: "magnifyingglass") }
                    .disabled(model.piece == nil)
                    .help("Search (⌘↩)")
            }
        }
        .alert("Save Query", isPresented: $naming) {
            TextField("Name", text: $saveName)
            Button("Save") { model.save(name: saveName) }
                .disabled(saveName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved queries are kept on this Mac and work on any transcription.")
        }
        .onAppear {
            model.attach(app: app, front: app.windows.first { $0.nsWindow?.isMainWindow == true || $0.nsWindow?.isKeyWindow == true })
        }
        .frame(minWidth: 900, minHeight: 560)
    }
}

// MARK: - Controls

private struct QueryControlsColumn: View {
    @Bindable var model: AnalyzerModel
    @Binding var naming: Bool
    @Binding var saveName: String

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Segments") {
                    Picker("Segment by", selection: $model.spec.segmentation) {
                        ForEach(QuerySegmentation.allCases, id: \.self) { Text(AnalyzerModel.segmentationName($0)).tag($0) }
                    }
                    .onChange(of: model.spec.segmentation) { model.spec = model.spec.normalized(vocal: model.vocal) }
                    if model.spec.segmentation == .sequenceOfTrajectories {
                        Stepper("Trajectories in each: \(model.spec.sequenceLength)", value: $model.spec.sequenceLength, in: 1...20)
                    }
                    Picker("Match", selection: $model.spec.every) {
                        Text("Every query").tag(true)
                        Text("Some query").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .disabled(model.spec.rows.count < 2)
                    LabeledContent("Duration") {
                        HStack(spacing: 4) {
                            TextField("Min", value: $model.spec.minDur, format: .number).frame(width: 52)
                            Text("to")
                            TextField("Max", value: $model.spec.maxDur, format: .number).frame(width: 52)
                            Text("s")
                        }
                        .multilineTextAlignment(.trailing)
                    }
                    .help("Leaves out matches shorter or longer than this, such as long silent phrases at the end of an unfinished transcription")
                }
                ForEach(model.spec.rows.indices, id: \.self) { i in
                    QueryRowSection(model: model, index: i)
                }
                Section {
                    Button { model.addRow() } label: { Label("Add Query", systemImage: "plus") }
                    Toggle("Common pitch range", isOn: $model.commonPitchRange)
                        .help("Draw every match on the same pitch scale, to compare them")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Menu("Saved") {
                    Button("Save Query…") { saveName = ""; naming = true }
                    if !model.saved.isEmpty {
                        Divider()
                        ForEach(model.saved) { q in Button(q.name) { model.load(q) } }
                        Divider()
                        Menu("Delete") { ForEach(model.saved) { q in Button(q.name) { model.deleteSaved(q) } } }
                    }
                }
                .fixedSize()
                Button("Export Results…") { exportResults() }
                    .disabled(model.answers.isEmpty)
                Spacer()
                Button("Search") { model.run() }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .buttonStyle(.borderedProminent)
            }
            .padding(10)
        }
    }

    private func exportResults() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose a folder for results.csv and a picture of each match."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.export(to: url); NSWorkspace.shared.activateFileViewerSelecting([url.appendingPathComponent("results.csv")]) }
        catch { NSAlert(error: error).runModal() }
    }
}

private struct QueryRowSection: View {
    @Bindable var model: AnalyzerModel
    let index: Int

    private var row: Binding<QueryRowSpec> {
        Binding(get: { model.spec.rows.indices.contains(index) ? model.spec.rows[index] : QueryRowSpec() },
                set: { if model.spec.rows.indices.contains(index) { model.spec.rows[index] = $0 } })
    }

    var body: some View {
        Section {
            Picker("Category", selection: row.category) {
                ForEach(model.categories, id: \.self) { Text(AnalyzerModel.categoryName($0)).tag($0) }
            }
            .onChange(of: row.wrappedValue.category) { model.spec = model.spec.normalized(vocal: model.vocal) }
            Picker("Segment", selection: row.designator) {
                ForEach(QueryRowSpec.designators(for: row.wrappedValue.category), id: \.self) { Text(AnalyzerModel.designatorName($0)).tag($0) }
            }
            value
        } header: {
            HStack {
                Text("Query \(index + 1)")
                Spacer()
                if model.spec.rows.count > 1 {
                    Button { model.removeRow(index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove this query")
                }
            }
        }
    }

    @ViewBuilder private var value: some View {
        switch row.wrappedValue.category {
        case .pitch:
            pitchPicker("Pitch", row.pitch)
        case .pitchSequenceStrict, .pitchSequenceLoose:
            Stepper("Pitches: \(row.wrappedValue.pitchSequence.count)", value: Binding(
                get: { row.wrappedValue.pitchSequence.count },
                set: { n in resize(&row.wrappedValue.pitchSequence, to: n, fill: row.wrappedValue.pitchSequence.last ?? QueryPitch()) }), in: 2...6)
            ForEach(row.wrappedValue.pitchSequence.indices, id: \.self) { j in
                pitchPicker("\(j + 1)", Binding(get: { row.wrappedValue.pitchSequence[safe: j] ?? QueryPitch() },
                                               set: { if row.wrappedValue.pitchSequence.indices.contains(j) { row.wrappedValue.pitchSequence[j] = $0 } }))
            }
        case .trajectoryID:
            trajectoryPicker("Trajectory", row.trajectoryID)
        case .trajSequenceStrict, .trajSequenceLoose:
            Stepper("Trajectories: \(row.wrappedValue.trajIdSequence.count)", value: Binding(
                get: { row.wrappedValue.trajIdSequence.count },
                set: { n in resize(&row.wrappedValue.trajIdSequence, to: n, fill: row.wrappedValue.trajIdSequence.last ?? 0) }), in: 2...6)
            ForEach(row.wrappedValue.trajIdSequence.indices, id: \.self) { j in
                trajectoryPicker("\(j + 1)", Binding(get: { row.wrappedValue.trajIdSequence[safe: j] ?? 0 },
                                                    set: { if row.wrappedValue.trajIdSequence.indices.contains(j) { row.wrappedValue.trajIdSequence[j] = $0 } }))
            }
        default:
            Picker("Label", selection: row.label) {
                ForEach(QueryRowSpec.labels(for: row.wrappedValue.category), id: \.self) { Text($0).tag($0) }
            }
        }
    }

    private func pitchPicker(_ title: String, _ binding: Binding<QueryPitch>) -> some View {
        Picker(title, selection: binding) {
            let choices = model.pitchChoices
            ForEach(choices.contains(binding.wrappedValue) ? choices : [binding.wrappedValue] + choices, id: \.self) {
                Text(model.pitchName($0)).tag($0)
            }
        }
    }

    private func trajectoryPicker(_ title: String, _ binding: Binding<Int>) -> some View {
        Picker(title, selection: binding) {
            ForEach(Array(Trajectory.names.enumerated()).filter { $0.offset != 12 }, id: \.offset) { Text($0.element).tag($0.offset) }
        }
    }

    private func resize<T>(_ a: inout [T], to n: Int, fill: T) {
        if a.count > n { a.removeLast(a.count - n) } else { while a.count < n { a.append(fill) } }
    }
}

// MARK: - Results

private struct QueryResults: View {
    @Bindable var model: AnalyzerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.message ?? "Set up a query and press Search.").font(.headline)
                if let s = model.answeredSummary { Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                if !model.answers.isEmpty {
                    Text("Click a match to go there in the editor; right-click for more.").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(12)
            Divider()
            if let piece = model.piece, !model.answers.isEmpty {
                let range = model.commonPitchRange ? MatchGeometry.commonRange(model.answers) : nil
                let longest = model.answers.map(\.duration).max() ?? 1
                ScrollView {
                    WrapLayout(spacing: 10) {
                        ForEach(Array(model.answers.enumerated()), id: \.offset) { i, a in
                            MatchThumbnail(answer: a, piece: piece, track: model.track, range: range, highlighted: model.chosen == i)
                                .frame(width: MatchThumbnail.width(for: a.duration, longest: longest), height: MatchThumbnail.height)
                                .contentShape(Rectangle())
                                .onTapGesture { model.reveal(i) }
                                .contextMenu {
                                    Button("Go to Match") { model.reveal(i) }
                                    Button("Loop Match") { model.loop(i) }
                                    Divider()
                                    Button("Copy Image") { copyImage(a, piece: piece, range: range) }
                                }
                                .help("\(a.title), \(String(format: "%.2f–%.2f s", a.startTime, a.endTime))")
                        }
                    }
                    .padding(12)
                }
            } else {
                Spacer()
            }
        }
    }

    private func copyImage(_ a: QueryAnswer, piece: Piece, range: MatchGeometry.Range?) {
        guard let img = MatchThumbnail.image(answer: a, piece: piece, track: model.track, range: range) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([img])
    }
}

/// Lays children out left to right, wrapping to a new row when the width runs out.
struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
        }
    }

    private struct Row { var items: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + s.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(i)
            rows[rows.count - 1].width += gap + s.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, s.height)
        }
        return rows
    }
}
#endif
