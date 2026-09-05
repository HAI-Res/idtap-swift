import SwiftUI
import IDTAPCanvas
import IDTAPCore

struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @Bindable var document: DocumentSession
    @State private var showMix = false
    @State private var showDisplay = false
    @State private var showVibrato = false
    @State private var showMeters = false
    @State private var showAnalyze = false
    @State private var showLabels = false
    @State private var showAssemblages = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if document.isReady {
                TimelineHost(document: document)
            } else {
                loading
            }
            Divider()
            TransportBar(document: document)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("‹ Library") { model.closeDocument() }
            Text(document.summary.title).font(.headline).lineLimit(1)
            if let raga = document.summary.ragaName {
                Text(raga).foregroundStyle(.secondary)
            }
            Spacer()
            if document.isEditable {
                Picker("Mode", selection: $document.editMode) {
                    ForEach(DocumentSession.EditMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                if document.piece?.tracks.first(where: { $0.id == document.editingTrack })?.hasSecondString == true {
                    Picker("String", selection: $document.editingString) {
                        Text("Main").tag(0)
                        Text("Second").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 130)
                }
                if (document.piece?.tracks.count ?? 0) > 1 {
                    Picker("Track", selection: $document.editingTrack) {
                        ForEach(document.piece?.tracks ?? []) { Text($0.name).tag($0.id) }
                    }
                    .frame(width: 160)
                }
                if document.editMode == .draw {
                    Picker("Shape", selection: $document.drawShapeID) {
                        ForEach(Array(Trajectory.names.enumerated()).filter { $0.offset != 12 && $0.offset != 11 }, id: \.offset) { Text($0.element).tag($0.offset) }
                    }
                    .frame(width: 200)
                    Text("\(document.pendingPoints.count) pts").foregroundStyle(.secondary)
                    Button("Commit (⏎)") { document.commitPendingPoints() }.disabled(document.pendingPoints.count < 2)
                }
                if document.selectedTrajectory?.id == 13 {
                    Button("Vibrato…") { showVibrato.toggle() }
                        .popover(isPresented: $showVibrato) { VibratoPanel(document: document).padding().frame(width: 300) }
                }
                Button("Assemblages…") { showAssemblages.toggle() }
                    .popover(isPresented: $showAssemblages) { AssemblagePanel(document: document).padding().frame(width: 520) }
                Button("Labels…") { showLabels.toggle() }
                    .popover(isPresented: $showLabels) { LabelsPanel(document: document).padding().frame(width: 560) }
                Button("Analyze…") { showAnalyze.toggle() }
                    .popover(isPresented: $showAnalyze) { AnalyzePanel(document: document).padding().frame(width: 460) }
                Button("Meters…") { showMeters.toggle() }
                    .popover(isPresented: $showMeters) { MeterPanel(document: document).padding().frame(width: 520) }
                if document.hasDraft && !document.isDirty {
                    Button("Restore draft") { document.restoreDraft() }.help("An unsaved draft from an earlier session exists for this transcription")
                    Button("Discard draft") { document.discardDraft() }
                }
                if document.isDirty { Text("edited").foregroundStyle(.secondary) }
                if let msg = document.lastEditMessage { Text(msg).foregroundStyle(.secondary).lineLimit(1) }
            }
            Button("Mix") { showMix.toggle() }
                .popover(isPresented: $showMix) { MixPanel(document: document).padding().frame(width: 360) }
            Button("Display") { showDisplay.toggle() }
                .popover(isPresented: $showDisplay) { DisplayPanel(document: document).padding().frame(width: 320) }
        }
        .padding(10)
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
