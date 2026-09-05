# idtap-swift

Native macOS editor and iPad player for [IDTAP](https://swara.studio), the Interactive
Digital Transcription and Analysis Platform for Hindustani music.

- `PLAN.md` — the engineering plan and the rules every contributor follows.
- `HANDOFF.md` — where things stand right now (kept current at every checkpoint).
- `docs/briefs/` — per-package briefs for the parallel workers.
- `Package.swift` — six Swift packages: `IDTAPScore`, `IDTAPCore`, `IDTAPDSP` (C++),
  `IDTAPAudio`, `IDTAPCanvas`, `IDTAPAPI`.
- `Apps/` — the SwiftUI app (xcodegen `project.yml`).

```bash
swift build && swift test
IDTAP_CONTRACT_DIR=../idtap-contract REQUIRE_CONTRACT=1 swift test   # with golden fixtures
bash scripts/pull-fixtures.sh                                         # real data (needs ssh)
```

Requires Xcode 26 / Swift 6.3 on macOS 15+. Targets macOS 15 and iPadOS 18.
