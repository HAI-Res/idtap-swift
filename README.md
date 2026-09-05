# idtap-swift

Native macOS editor and iPad player for [IDTAP](https://swara.studio), the Interactive
Digital Transcription and Analysis Platform for Hindustani music.

**Status (2026-09-05):** the macOS player works end to end against local documents: sign-in
client, model port with contract conformance, single-clock C++ audio engine (sitar, chikari,
sarangi, vocal, metronome, tuning drones, time-stretch), motion-free Metal/CoreGraphics
timeline. First run against swara.studio needs a browser sign-in. Editing is not started.

- `PLAN.md` — the engineering plan and the rules every contributor follows.
- `HANDOFF.md` — where things stand right now (kept current at every checkpoint).
- `docs/briefs/` — per-package briefs for the parallel workers.
- `Package.swift` — `IDTAPScore`, `IDTAPCore`, `IDTAPDSP` (C++ behind a C ABI),
  `IDTAPAudio`, `IDTAPCanvas`, `IDTAPAPI`, plus `IDTAPAPISmoke` (manual server smoke).
- `Apps/` — the SwiftUI app (xcodegen `project.yml`; run `xcodegen generate` in `Apps/`).

```bash
swift build && swift test                                              # 255 tests
IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1 swift test     # with golden fixtures
cd Apps && xcodegen generate && xcodebuild -scheme IDTAP-macOS build   # the app
bash scripts/pull-fixtures.sh                                          # real data (needs ssh)
```

Shell verification of the built app uses environment variables (AppKit swallows some argv
combinations): `IDTAP_DEMO=1 IDTAP_PLAY=1 IDTAP_EXIT_AFTER=6`, `IDTAP_PIECE=<json>`,
`IDTAP_RECORDING=<audio file>`, `IDTAP_SPEED=0.5`, `IDTAP_RENDER=out.wav`. Run the binary
directly with output redirected to a file.

Requires Xcode 26 / Swift 6.3 on macOS 15+. Targets macOS 15 and iPadOS 18 (the iOS platform
must be installed in Xcode to build the iPad target).

Third-party: Signalsmith Stretch and Signalsmith Linear (MIT), vendored under
`Sources/IDTAPDSP/src/stretch` with licenses in `Sources/IDTAPDSP/licenses`.
