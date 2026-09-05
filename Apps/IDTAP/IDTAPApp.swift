import SwiftUI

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
                .frame(minWidth: 900, minHeight: 560)
        }
        #if os(macOS)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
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
                Divider()
                Button("Scroll Left") { model.document?.stepScroll(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(model.document == nil)
                Button("Scroll Right") { model.document?.stepScroll(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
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
                PlayerView(document: doc)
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
    }
}
