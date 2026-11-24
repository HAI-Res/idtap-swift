#if os(macOS)
import SwiftUI
import AppKit

/// File > Set Up Models…: what is installed on this Mac for transcription, and a button for each piece.
struct ModelSetupView: View {
    let app: AppModel
    @State private var installer = ModelInstaller.shared
    @State private var folderProblem: String?

    private var missing: [ModelInstaller.Component] { ModelInstaller.Component.allCases.filter { !installer.isInstalled($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Models on this Mac").font(.title3.weight(.semibold))
            Text("Transcribing on this Mac needs these installed once, in \(ModelSetup.home.path). The lab's models are downloaded from swara.studio with your sign-in; the rest come from their public hosts. Apple silicon only.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if app.user == nil {
                HStack {
                    Text("Not signed in to swara.studio.").font(.callout)
                    Button("Sign In…") { Task { await app.signIn() } }
                }
            }
            VStack(spacing: 0) {
                ForEach(ModelInstaller.Component.allCases) { c in
                    row(c)
                    if c != ModelInstaller.Component.allCases.last { Divider() }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            if let folderProblem { Text(folderProblem).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Install from Folder…") { installFromFolder() }
                    .disabled(installer.isBusy)
                    .help("Use a copy of the model pack on disk (manifest.json and its archives) instead of downloading from swara.studio.")
                Spacer()
                if installer.isBusy {
                    Button("Stop") { installer.cancel() }
                } else {
                    Button(missing.isEmpty ? "Everything Is Installed" : "Install Everything Missing") {
                        installer.install(missing, transport: app.modelTransport)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(missing.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    @ViewBuilder private func row(_ c: ModelInstaller.Component) -> some View {
        let state = installer.status[c] ?? .idle
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: installer.isInstalled(c) ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(installer.isInstalled(c) ? Color.green : Color.secondary)
                .font(.title3).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(c.title).font(.body.weight(.medium))
                Text(c.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                switch state {
                case .working(let text):
                    HStack(spacing: 8) {
                        if let f = installer.fraction[c] {
                            ProgressView(value: f).frame(width: 160)
                            Text("\(Int(f * 100))%").font(.caption.monospacedDigit())
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(text).font(.caption)
                    }
                    .padding(.top, 2)
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .idle:
                    EmptyView()
                }
            }
            Spacer(minLength: 8)
            if case .working = state { EmptyView() } else {
                Button(installer.isInstalled(c) ? "Reinstall" : "Install") {
                    installer.install([c], transport: app.modelTransport)
                }
                .disabled(installer.isBusy)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func installFromFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Choose the model pack folder (it holds manifest.json)."
        folderProblem = nil
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) else {
            folderProblem = "\(url.lastPathComponent) has no manifest.json, so it is not a model pack."
            return
        }
        let wanted = ModelInstaller.Component.allCases.filter { $0.fromPack && !installer.isInstalled($0) }
        installer.install(wanted.isEmpty ? ModelInstaller.Component.allCases.filter(\.fromPack) : wanted,
                          transport: app.modelTransport, pack: url)
    }
}
#endif
