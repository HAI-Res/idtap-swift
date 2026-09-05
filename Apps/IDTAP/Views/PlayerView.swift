import SwiftUI
import IDTAPCanvas

struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @Bindable var document: DocumentSession
    @State private var showMix = false
    @State private var showDisplay = false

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
