import SwiftUI
import IDTAPCanvas
import IDTAPCore

/// The editor screen, laid out like the web app: a transport bar on top, a fixed-height
/// controls panel with tabs under it, the mode row, then the timeline filling the rest with
/// the overview strip along the bottom. Nothing pops over the timeline.
struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @Bindable var document: DocumentSession
    @AppStorage("studio.swara.idtap.controlsTab") private var controlsTab = "Display"
    @AppStorage("studio.swara.idtap.controlsShown") private var controlsShown = true

    private let tabs = ["Display", "Mix", "Meters", "Labels", "Assemblages", "Analyze"]

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            TransportBar(document: document)
            Divider()
            if controlsShown {
                controlsPanel
                    .frame(height: 200)
                Divider()
            }
            if document.isReady {
                if document.isEditable { modeRow; Divider() }
                TimelineHost(document: document)
                Divider()
                OverviewStripRepresentable(
                    viewport: document.viewport,
                    displayPiece: document.piece?.display,
                    spectrogram: document.spectrogram,
                    showsSpectrogram: document.showSpectrogram,
                    colormap: Colormap(rawValue: document.colormap) ?? .viridis,
                    intensityPower: document.intensity,
                    onCenterRequest: { t in document.centerViewport(on: t) })
                    .frame(height: 56)
            } else {
                loading
            }
        }
    }

    private var titleBar: some View {
        HStack(spacing: 12) {
            Button("‹ Library") { model.closeDocument() }
            Text(document.summary.title).font(.headline).lineLimit(1)
            if let raga = document.summary.ragaName { Text(raga).foregroundStyle(.secondary) }
            if let name = document.summary.ownerName { Text(name).foregroundStyle(.tertiary) }
            Spacer()
            if let msg = document.lastEditMessage { Text(msg).foregroundStyle(.secondary).lineLimit(1) }
            if document.hasDraft && !document.isDirty {
                Button("Restore draft") { document.restoreDraft() }
                Button("Discard draft") { document.discardDraft() }
            }
            if document.isDirty { Text("edited").foregroundStyle(.secondary) }
            if document.canSave {
                Button("Save") { Task { await document.save() } }.disabled(!document.isDirty)
            }
            Toggle("Controls", isOn: $controlsShown).toggleStyle(.checkbox)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var controlsPanel: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(tabs, id: \.self) { tab in
                    Button(tab) { controlsTab = tab }
                        .buttonStyle(.plain)
                        .padding(.vertical, 4).padding(.horizontal, 10)
                        .frame(width: 120, alignment: .leading)
                        .background(controlsTab == tab ? Color.accentColor.opacity(0.18) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
            }
            .padding(8)
            Divider()
            ScrollView {
                Group {
                    switch controlsTab {
                    case "Mix": MixPanel(document: document)
                    case "Meters": MeterPanel(document: document)
                    case "Labels": LabelsPanel(document: document)
                    case "Assemblages": AssemblagePanel(document: document)
                    case "Analyze": AnalyzePanel(document: document)
                    default: DisplayPanel(document: document)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The web's mode selector: what a click on the timeline does.
    private var modeRow: some View {
        HStack(spacing: 12) {
            Picker("", selection: $document.editMode) {
                ForEach(DocumentSession.EditMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if (document.piece?.tracks.count ?? 0) > 1 {
                Picker("Track", selection: $document.editingTrack) {
                    ForEach(document.piece?.tracks ?? []) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
            }
            if document.piece?.tracks.first(where: { $0.id == document.editingTrack })?.hasSecondString == true {
                Picker("String", selection: $document.editingString) {
                    Text("Main").tag(0)
                    Text("Second").tag(1)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if document.editMode == .draw {
                Picker("Shape", selection: $document.drawShapeID) {
                    ForEach(Array(Trajectory.names.enumerated()).filter { $0.offset != 12 }, id: \.offset) { Text($0.element).tag($0.offset) }
                }
                .fixedSize()
                Text("\(document.pendingPoints.count) points").foregroundStyle(.secondary)
                Button("Commit ⏎") { document.commitPendingPoints() }.disabled(document.pendingPoints.count < 2)
            }
            if document.selectedTrajectory?.id == 13 {
                VibratoInline(document: document)
            }
            Spacer()
            Text(document.selection.isEmpty ? "" : "\(document.selection.count) selected").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var loading: some View {
        VStack(spacing: 10) {
            Text(document.status)
            if document.mediaProgress > 0, document.mediaProgress < 1 {
                ProgressView(value: document.mediaProgress).frame(width: 240)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Compact vibrato controls for the mode row.
struct VibratoInline: View {
    @Bindable var document: DocumentSession
    var body: some View {
        let v = document.selectedTrajectory?.vibObj ?? VibratoObject()
        HStack(spacing: 6) {
            Text("Vibrato").foregroundStyle(.secondary)
            Stepper("periods \(Int(v.periods))", value: Binding(get: { v.periods }, set: { document.setVibratoSelected(VibratoObject(periods: $0, vertOffset: v.vertOffset, initUp: v.initUp, extent: v.extent)) }), in: 1...40, step: 1)
            Stepper(String(format: "extent %.3f", v.extent), value: Binding(get: { v.extent }, set: { document.setVibratoSelected(VibratoObject(periods: v.periods, vertOffset: v.vertOffset, initUp: v.initUp, extent: $0)) }), in: 0...0.5, step: 0.005)
        }
        .font(.caption)
    }
}
