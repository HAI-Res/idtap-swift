// Manual smoke against the real swara.studio. NOT part of the library products and not run
// by any test: it opens a browser and needs Jon at the keyboard for the Google leg.
//
//   swift run IDTAPAPISmoke                       list, using the stored keychain token
//   swift run IDTAPAPISmoke --signin              sign in first (opens a browser)
//   swift run IDTAPAPISmoke --media <audioID>     also download one recording's media
//   swift run IDTAPAPISmoke --base http://…       point at a dev server
//   swift run IDTAPAPISmoke --signout
//
// The token goes in the real keychain under `studio.swara.idtap`, so a second run signs in
// silently. Everything printed here is what the app will see.

import Foundation
import IDTAPAPI

func value(after flag: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: flag),
          CommandLine.arguments.index(after: i) < CommandLine.arguments.endIndex else { return nil }
    return CommandLine.arguments[CommandLine.arguments.index(after: i)]
}

let baseURL = URL(string: value(after: "--base") ?? "https://swara.studio")!
let client = IDTAPClient(baseURL: baseURL)

func run() async {
    print("base: \(baseURL.absoluteString)")

    if CommandLine.arguments.contains("--signout") {
        await client.signOut()
        print("signed out; keychain entry cleared")
        exit(0)
    }

    var user = await client.restoreSession()
    if user == nil {
        // Opening a browser is not something an accidental run should do, so it is opt-in.
        guard CommandLine.arguments.contains("--signin") else {
            print("no stored session. Re-run with --signin to open the browser and sign in.")
            exit(2)
        }
        print("opening the browser; complete the Google sign-in there")
        do { user = try await client.signIn() }
        catch { print("sign-in failed: \(error)"); exit(1) }
    }
    print("signed in as \(user?.name ?? user?.email ?? user?.uid ?? "?") (uid \(user?.uid ?? "?"))")

    do {
        let list = try await client.transcriptions()
        print("\(list.count) transcriptions visible; \(list.filter(\.canEdit).count) editable")
        for t in list.prefix(10) {
            let dur = t.durTot.map { String(format: "%.0fs", $0) } ?? "—"
            print("  \(t.canEdit ? "✎" : " ") \(t.id)  \(t.title)  [\(t.ragaName ?? "—")] \(dur)  audio=\(t.audioID ?? "—")")
        }

        if let first = list.first(where: { $0.audioID != nil }) {
            let piece = try await client.transcriptionJSON(id: first.id)
            print("transcription document: \(piece.count) bytes")
            if let raga = first.ragaName {
                let rules = try await client.ragaRulesJSON(name: raga)
                print("raga rules for \(raga): \(rules.count) bytes")
            }
            let recording = try await client.audioRecordingJSON(id: first.audioID!)
            print("audioRecording document: \(recording.count) bytes")
        }

        if let audioID = value(after: "--media") ?? list.first(where: { $0.audioID != nil })?.audioID,
           CommandLine.arguments.contains("--media") {
            print("downloading media for \(audioID) …")
            var lastTick = -1
            let bundle = try await client.media(audioID: audioID) { fraction in
                let tick = Int(fraction * 20)
                if tick != lastTick { lastTick = tick; FileHandle.standardError.write(Data(".".utf8)) }
            }
            print("")
            print("audio:     \(bundle.audioURL.path)")
            print("spec .gz:  \(bundle.specDataURL?.path ?? "—")")
            print("spec .u8:  \(bundle.specBytesURL?.path ?? "—")")
            print("shape:     \(bundle.specShapeURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "—")")
            print("melograph: \(bundle.melographURL?.path ?? "—")")
            print("cache holds \(client.cache.totalBytes() / 1_048_576) MB")
        }
    } catch {
        print("failed: \(error)")
        exit(1)
    }
    exit(0)
}

Task { await run() }
RunLoop.main.run()
