# HANDOFF — idtap-swift

Updated: 2026-09-05 (integrator session `idtap-platform-56`)

## State

- M0: skeleton builds and `swift test` passes (4 smoke tests). Interfaces fixed in
  `Sources/IDTAPScore/Score.swift`, `Sources/IDTAPDSP/include/idtap_dsp.h`, and the stub
  public surfaces of `IDTAPCanvas`, `IDTAPAPI`, `IDTAPAudio`.
- Four worker sessions are being opened on branches `pkg/core`, `pkg/audio`, `pkg/canvas`,
  `pkg/api` in worktrees under `~/Documents/2026/idtap_project/idtap-swift-wt/`.
- The integrator builds `Apps/IDTAP` (macOS SwiftUI shell) against the stub surfaces on main.

## Blocked on Jon

- `bash scripts/pull-fixtures.sh` from an interactive shell (1Password ssh agent). Until then
  workers use synthetic data and the contract fixtures.
- Browser sign-in when the app first runs.

## Next steps (in order)

1. Workers reach M1 (see briefs); each writes `Sources/<pkg>/HANDOFF.md` and messages the
   integrator.
2. Integrator merges green branches into main, adapts `DisplayDescription → DisplayPiece`,
   wires `AudioEngine` + `TimelineView` + `IDTAPClient` into `Apps/IDTAP`.
3. First real run with Jon at the browser.
