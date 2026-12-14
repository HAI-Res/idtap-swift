// swift-tools-version: 6.0
import PackageDescription

// idtap-swift — native macOS/iPadOS port of IDTAP.
//
// Package layout (see PLAN.md):
//   IDTAPScore   shared playback-score types (no deps). The contract between Core and Audio.
//   IDTAPCore    domain model port (Pitch, Trajectory, Phrase, Piece, Raga, Meter…) + Piece→Score.
//   IDTAPDSP     C++ real-time engine behind a C ABI (synth voices, transport, streaming, stretch).
//   IDTAPAudio   Swift facade over IDTAPDSP: AVAudioEngine host, command queue, offline render, and the
//                vocal voice (IdtapKlatt) rendered ahead into the engine.
//   IDTAPCanvas  Timeline drawing (CoreGraphics + Metal spectrogram) in a view that owns its viewport.
//   IDTAPAPI     swara.studio client: sign-in, transcriptions, recordings, media cache.
//   IDTAPAnalysis  spectrogram + melograph of a recording on this Mac (the server's, made locally).
//
// Swift 5 language mode on purpose: strict concurrency checking is a later cleanup, not a
// day-one tax on four parallel workers.

let package = Package(
    name: "idtap-swift",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "IDTAPScore", targets: ["IDTAPScore"]),
        .library(name: "IDTAPCore", targets: ["IDTAPCore"]),
        .library(name: "IDTAPDSP", targets: ["IDTAPDSP"]),
        .library(name: "IDTAPAudio", targets: ["IDTAPAudio"]),
        .library(name: "IDTAPCanvas", targets: ["IDTAPCanvas"]),
        .library(name: "IDTAPAPI", targets: ["IDTAPAPI"]),
        .library(name: "IDTAPAnalysis", targets: ["IDTAPAnalysis"]),
    ],
    targets: [
        .target(name: "IDTAPScore"),
        // Packs/: the PROP-9 phoneme packs, copied verbatim from idtap-contract/packs (a test
        // asserts they are byte-identical to the contract's, so they cannot drift).
        .target(name: "IDTAPCore", dependencies: ["IDTAPScore"], exclude: ["HANDOFF.md"],
                resources: [.copy("Packs")]),
        .target(
            name: "IDTAPDSP",
            path: "Sources/IDTAPDSP",
            sources: ["src"],
            publicHeadersPath: "include",
            cxxSettings: [.headerSearchPath("src")]
        ),
        // IDTAP's Klatt voice (HAI-Res/idtap-klatt, Rust), shared with the web app and the Python client.
        // Built by scripts/build-klatt.sh at the commit in KLATT_COMMIT; run it before the first build.
        .binaryTarget(name: "IdtapKlatt", path: "vendor/IdtapKlatt.xcframework"),
        .target(name: "IDTAPAudio", dependencies: ["IDTAPDSP", "IDTAPScore", "IdtapKlatt"], exclude: ["HANDOFF.md"]),
        .target(name: "IDTAPCanvas", dependencies: ["IDTAPScore"], exclude: ["HANDOFF.md"]),
        .target(name: "IDTAPAPI", exclude: ["HANDOFF.md"], linkerSettings: [.linkedLibrary("z")]),
        .target(name: "IDTAPAnalysis", dependencies: ["IDTAPCanvas"]),
        // Manual smoke against the real swara.studio (needs a human at the browser).
        // Deliberately NOT a package product: nothing depends on it and nothing ships it.
        .executableTarget(name: "IDTAPAPISmoke", dependencies: ["IDTAPAPI"]),
        .executableTarget(name: "IDTAPRender", dependencies: ["IDTAPCore", "IDTAPAudio", "IDTAPScore"]),

        .testTarget(name: "IDTAPCoreTests", dependencies: ["IDTAPCore", "IDTAPScore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "IDTAPAudioTests", dependencies: ["IDTAPAudio", "IDTAPScore", "IDTAPCore", "IdtapKlatt"]),
        .testTarget(name: "IDTAPCanvasTests", dependencies: ["IDTAPCanvas"]),
        .testTarget(name: "IDTAPAPITests", dependencies: ["IDTAPAPI"]),
        .testTarget(name: "IDTAPAnalysisTests", dependencies: ["IDTAPAnalysis", "IDTAPCanvas"]),
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)
