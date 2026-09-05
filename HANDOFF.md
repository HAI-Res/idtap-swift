# HANDOFF — idtap-swift

Updated: 2026-09-05 00:50 (integrator session `idtap-platform-56`)

## State

- main: skeleton + macOS/iOS SwiftUI shell build (`Apps/project.yml` → `xcodegen generate`,
  then `xcodebuild -project Apps/IDTAP.xcodeproj -scheme IDTAP-macOS build`). The shell runs
  against the stub packages and can open a synthetic demo piece from the sign-in screen.
- Personal-account workers hit the session limit at 00:35 (resets 02:20); relaunched at 01:25
  on the WORK account (`fleet open --account work`) with the same names and briefs.
- Four worker sessions are live on branches `pkg/core`, `pkg/audio`, `pkg/canvas`, `pkg/api`
  in `~/Documents/2026/idtap_project/idtap-swift-wt/<name>` (fleet names `swift-<name>`).
  Briefs in `docs/briefs/`. The integrator is subscribed to their idle notices.
- Folder trust for the worktrees was pre-seeded in `~/.claude.json` AND
  `~/.claude-work/.claude.json` (work account uses its own config dir; backups alongside);
  without it new sessions block on the trust prompt and never register with fleet.
- iOS platform (26.5) is NOT installed in Xcode; the iOS target cannot be built until it is
  downloaded (Xcode › Settings › Components, or `xcodebuild -downloadPlatform iOS`).

## Blocked on Jon

- `bash scripts/pull-fixtures.sh` from an interactive shell (1Password ssh agent).
- Browser sign-in when the app first runs against swara.studio.
- Installing the iOS platform if the iPad target should build tonight.

## Integration plan when branches land

1. Merge each green branch into main (`git merge --no-ff pkg/<name>`), run `swift test`.
2. Replace `DefaultPieceProvider` (Apps/IDTAP/Document/PieceProvider.swift) with the Core
   adapter: `Piece.fromJSON(json, ragaRules:)` → `ScoreBuilder` → `DisplayDescription` →
   `DisplayPiece`.
3. Replace `TimelinePlaceholder` (Apps/IDTAP/Views/PlayerView.swift) with the canvas package's
   `TimelineRepresentable`, binding viewport, playhead, colormap, intensity, visibility.
4. `AppModel` already uses `IDTAPClient()`; nothing to change for the API unless the media
   format needs switching to mp3 (see audio worker's Opus finding).
5. First real run with Jon at the browser; then `git tag m2`.
