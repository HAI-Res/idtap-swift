import SwiftUI

/// The web's #nav: black strip, white router links, user image at the right.
struct NavBarView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 0) {
            ForEach(["Transcriptions", "Editor", "Recordings", "Raag Editor", "Analyzer"], id: \.self) { name in
                Button(name) {
                    switch name {
                    case "Transcriptions": model.closeDocument()
                    case "Editor": break
                    default: model.lastError = "\(name) is not in the native app yet; use the web app."
                    }
                }
                .buttonStyle(.plain)
                .font(WebTheme.font(14))
                .foregroundStyle(WebTheme.text)
                .padding(.horizontal, 10)
                .frame(height: WebTheme.navHeight)
            }
            Spacer()
            if let user = model.user {
                Text(String((user.name ?? user.email ?? "?").prefix(1)).uppercased())
                    .font(WebTheme.font(16, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: WebTheme.navHeight - 8, height: WebTheme.navHeight - 8)
                    .background(Color(white: 0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .padding(4)
                    .help(user.name ?? user.email ?? "")
            }
        }
        .frame(height: WebTheme.navHeight)
        .background(WebTheme.black)
    }
}
