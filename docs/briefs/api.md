# Brief: IDTAPAPI (fleet session `swift-api`, branch `pkg/api`)

You own `Sources/IDTAPAPI` and `Tests/IDTAPAPITests` in the worktree
`~/Documents/2026/idtap_project/idtap-swift-wt/api`. Read `PLAN.md` first. Do not edit other
packages. `Client.swift` declares the protocol the app uses; implement it, add what you need,
keep what is there.

## Goal

A client for `https://swara.studio` that signs in through the system browser, calls the
server's existing WEB routes with the session cookie, and downloads media into a local cache.
Works on macOS and iPadOS. No server changes are needed for macOS; iPad sign-in needs one small
server change which YOU write as a PR against `idtap-platform` (see below).

## Facts about the server (verified in `idtap-platform/server/*.ts`)

- **Two auth schemes exist. Use the session one.** `/api/*` routes require a Google ID token
  as Bearer (server.ts:301-319) — that is for the Python client and useless here. The web
  routes identify the caller from the `sid` cookie, a server-signed JWT (server.ts:200-232),
  and that is what the desktop exchange hands out.
- **Sign-in flow** (authRoutes.ts:100-235, Electron reference `desktop/src/auth.mjs`):
  1. Generate `code_verifier` (32 random bytes, base64url), `challenge = base64url(sha256(verifier))`,
     `state` (24 random bytes, base64url). Start a loopback HTTP listener on 127.0.0.1, port 0.
  2. Open the system browser at
     `GET /auth/desktop?port=<port>&state=<state>&challenge=<challenge>`.
  3. The server redirects the browser to `http://127.0.0.1:<port>/callback?code=…&state=…`
     after Google. Verify `state`; ignore (respond 400, keep listening) on mismatch.
  4. `POST /session/desktop/exchange` JSON `{ "code", "code_verifier" }` →
     `{ "token": <jwt>, "user": { sub, uid, email, name } }`. Codes live 60 s, single use.
  5. Store the token in the Keychain (service `studio.swara.idtap`, account = base URL).
  6. Show a "you can close this tab" page on the loopback response.
  On macOS use `ASWebAuthenticationSession` with `prefersEphemeralWebBrowserSession = false`
  and a callback URL scheme is NOT usable with a loopback redirect; so on macOS open the URL
  with `NSWorkspace.shared.open` and run the listener with `Network.framework` (`NWListener`
  on `127.0.0.1`). Reuse `ASWebAuthenticationSession` on iOS with a custom scheme (below).
- **Every request**: header `Cookie: sid=<token>`. Disable URLSession's cookie storage
  (`httpCookieStorage = nil`, `httpShouldSetCookies = false`) and attach the header yourself.
  The server re-issues the cookie past half its 7-day life: read `Set-Cookie: sid=…` from
  responses and update the stored token (the Electron proxy does this, localServer.mjs:121-127).
- **Mutations** additionally need header `X-IDTAP-Client: web` (server.ts:246-252). Send it on
  every request; it is harmless on GETs.
- **Routes to implement** (web ones, not `/api`):
  - `GET /session/me` → current user or 401.
  - `POST /session/logout`.
  - `GET /getAllTranscriptions?sortKey="title"&sortDir=1&newPermissions=true` — note the query
    values are JSON-encoded strings (`JSON.parse` server-side, server.ts:425-497); returns an
    array of projected documents (title, dateCreated, dateModified, _id, durTot, raga{name},
    userID, permissions, name, family_name, given_name, audioID, instrumentation,
    explicitPermissions{edit,view,publicView}, soloist, soloInstrument). Map to
    `TranscriptionSummary`; `canEdit` = userID == me || explicitPermissions.edit contains me
    (see `shared/authz.ts` for the exact rule and port it).
  - `POST /getOneTranscription` body `{ "_id": "<id>" }` → the full document (raw `Data`).
  - `GET /getAudioRecording?_id=<audioID>` → recording document (raw `Data`; the app needs
    `duration` and `title`).
  - `GET /getRaagRule?name=<raga name>` → `{ rules, updatedDate }` (raw `Data`).
  - Media (static, no auth today but send the cookie anyway):
    `/audio/opus/<audioID>.opus`, `/audio/mp3/<audioID>.mp3`, `/audio/wav/<audioID>.wav`,
    `/spec_data/<audioID>/spec_data.gz`, `/spec_data/<audioID>/spec_shape.json`,
    `/melographs/<audioID>/melograph.json`. Download `.opus` by default; expose a
    `preferredAudioFormat` so the integrator can switch to mp3 if the audio worker finds Opus
    unsupported by AVAudioFile.
  - `POST /updateTranscription` (later, M4) — declare it, implement if time allows: body is the
    Piece JSON with `_id`; needs both headers.
- **Media cache**: `~/Library/Caches/studio.swara.idtap/media/<audioID>/{audio.opus,
  spec_data.gz, spec_shape.json, melograph.json}` on macOS (`FileManager.cachesDirectory`), same
  under the app container on iOS. Use `URLSession.downloadTask` with a progress callback;
  resume on failure; skip when the file exists and its size matches a `HEAD` Content-Length
  (the server sends `no-store`, so ignore HTTP caching entirely). Also decompress
  `spec_data.gz` once into `spec_data.u8` (use `Compression` framework or `libz` via
  `zlib` — `import zlib` is available on Apple platforms) so the canvas reads raw bytes.

## iPad sign-in (server PR)

`/auth/desktop` only knows loopback ports. Add an allow-listed custom-scheme redirect:
`GET /auth/desktop?redirect=idtap://auth/callback&state=…&challenge=…`, validated against a
constant allow-list `['idtap://auth/callback']`, with the callback redirecting to
`<redirect>?code=…&state=…`. Implement in `idtap-platform/server/authRoutes.ts` on a branch
`feat/native-auth-redirect` in the worktree `~/Documents/2026/idtap_project/idtap-swift-wt/platform`
(create it with `git -C ~/Documents/2026/idtap_project/idtap-platform worktree add
../idtap-swift-wt/platform -b feat/native-auth-redirect`), add a test next to
`src/ts/tests/desktopAuth.test.ts`, run `pnpm test --run desktopAuth` there, and open a PR
with `gh pr create` (never push to main). Then implement the iOS path in Swift with
`ASWebAuthenticationSession(url:callbackURLScheme: "idtap")`. Do this AFTER the macOS path is
green.

## Deliverables and acceptance (tests in `Tests/IDTAPAPITests`)

1. `PKCE` helpers: verifier/challenge/state generation matches the server's validators
   (43-char challenge, base64url alphabet).
2. Loopback listener test: start the listener, `GET /callback?code=abc&state=<right>` → the
   flow resolves with the code; wrong state → 400 and still listening.
3. Exchange + cookie handling against a local mock server (`NWListener`-based or a tiny
   `HTTPServer` in the test) that implements `/session/desktop/exchange`, `/session/me` with
   sliding `Set-Cookie`, `/getAllTranscriptions`, `/getOneTranscription`, and static media —
   asserts headers (`Cookie`, `X-IDTAP-Client`), JSON query encoding, token refresh, cache
   behaviour (second download is a no-op), gunzip of spec_data.
4. `TranscriptionSummary` mapping test with a document copied from the server projection.
5. `authz` port test for `canView`/`canEdit` mirroring `shared/authz.ts` cases.
6. Keychain store test (may be skipped in CI if the keychain is unavailable; guard).
7. `Sources/IDTAPAPI/HANDOFF.md`: what is real, what is stubbed, the PR URL for the server
   change.

## Working rules

- `swift build && swift test --filter IDTAPAPITests` green before every commit; commit per
  feature; `git push -u origin pkg/api` after each.
- Never call the real server from tests. A manual smoke against swara.studio is fine from an
  ad-hoc executable target you keep out of the package products (or `swift run` script);
  sign-in there requires Jon at the browser — coordinate through the integrator.
- When done or blocked: `SendMessage(to: "idtap-platform-56", ...)` with branch, commit, test
  counts, and the server PR URL.
