# IDTAPAPI — handoff

Branch `pkg/api`. `swift build && swift test --filter IDTAPAPITests` → **69 tests, 0 failures.**

The swara.studio client: sign-in, the web routes the app reads, and a media cache. It has no
dependency on any other package in the repo, and nothing in the test suite ever contacts the
real server.

## What is real

Everything in the brief's acceptance list, plus the iPad path.

| Piece | File | State |
|---|---|---|
| PKCE verifier / state / challenge | `PKCE.swift` | real, pinned to the server's validators |
| Loopback OAuth callback listener | `LoopbackListener.swift`, `MiniHTTP.swift` | real (NWListener) |
| macOS sign-in (browser + loopback + exchange) | `Client.swift`, `SystemBrowser.swift` | real |
| iPad sign-in (custom scheme) | `CustomSchemeSignIn.swift` | real; **needs server PR #50 merged** |
| Session cookie handling, sliding re-issue | `Transport.swift` | real |
| Keychain token storage | `TokenStore.swift` | real |
| `shared/authz.ts` port | `Authz.swift` | real, both permission shapes |
| `/getAllTranscriptions` → `[TranscriptionSummary]` | `Documents.swift` | real, legacy shapes handled |
| `/getOneTranscription`, `/getRaagRule`, `/getAudioRecording` | `Client.swift` | real, raw `Data` |
| `/updateTranscription` | `Client.swift` | implemented, only smoke-tested against the mock |
| Media download + cache + resume | `Download.swift`, `MediaCache.swift` | real |
| gunzip `spec_data.gz` → `spec_data.u8` | `Gzip.swift` | real (zlib) |

## What the integrator needs to know

- **Entry point.** `IDTAPClient(baseURL:)`. `restoreSession()` at launch (cheap, one request,
  clears a dead token), then `transcriptions()`, `transcriptionJSON(id:)`,
  `audioRecordingJSON(id:)`, `ragaRulesJSON(name:)`, `media(audioID:progress:)`.
- **`signIn()` picks its transport by platform** — loopback on macOS, `idtap://auth/callback`
  on iOS. Override with `client.signInTransport`. On iOS the app must declare the scheme in
  Info.plist (`CFBundleURLTypes` → `CFBundleURLSchemes` → `["idtap"]`) **and PR #50 must be
  deployed**; until then iPad sign-in gets a 400 from `/auth/desktop`.
- **The client is not thread-safe.** `currentUser` and the token are mutated without a lock.
  Drive it from one place (a `@MainActor` view model); it is marked `@unchecked Sendable` so
  that is not enforced by the compiler.
- **Raw `Data` on purpose** for transcription / raga / recording documents: the contract
  fixtures are the authority on those shapes and a second decoder here would only drift.
  Only the list projection is decoded, because `canEdit` has to be computed somewhere.
- **`preferredAudioFormat`** (`.opus` default) switches the media route to `.mp3` / `.wav` in
  one line, for the audio worker's AVAudioFile finding.
- **`MediaBundle.specBytesURL`** is the gunzipped uint8 matrix (`spec_data.u8`), written once
  at download time. The canvas should read that, not the `.gz`. Dimensions come from
  `specShapeURL` (`{"shape":[rows, cols]}`).
- **Cache location** `~/Library/Caches/studio.swara.idtap/media/<audioID>/`, and the same
  path expression inside the app container on iOS. `cache.evict(audioID:)` / `evictAll()` /
  `totalBytes()` back a "clear downloads" affordance.
- **Interface additions** (all additive, nothing renamed or removed):
  `TranscriptionSummary` gained `canView`, `dateCreated`, `durTot`, `ownerName`, `soloist`,
  `soloInstrument`, `location` — all defaulted, so the stub's initialiser still compiles.
  `SessionUser` gained `sub` (defaulted). `MediaBundle` gained `specBytesURL` (defaulted).
  `IDTAPClientProtocol` is unchanged.
- **`Package.swift`**: `IDTAPAPI` gained `linkerSettings: [.linkedLibrary("z")]`, and there is
  a new `IDTAPAPISmoke` **executable target with no product** — nothing depends on it and
  nothing ships it.

## Manual smoke against the real server

```
swift run IDTAPAPISmoke --signin            # opens a browser; Jon completes Google sign-in
swift run IDTAPAPISmoke                     # reuses the keychain token, lists transcriptions
swift run IDTAPAPISmoke --media <audioID>   # downloads one recording's media
swift run IDTAPAPISmoke --signout
swift run IDTAPAPISmoke --base http://localhost:3000
```

Signing in opens a browser, so it is opt-in behind `--signin`; a bare run just reports that
there is no stored session. **This has not been run against swara.studio yet** — it needs Jon
at the browser. Everything below the browser is covered by the mock-server tests.

## Server PR

<https://github.com/HAI-Res/idtap-platform/pull/50> — `feat(auth): allow-listed custom-scheme
redirect for native sign-in`, branch `feat/native-auth-redirect`, worktree
`~/Documents/2026/idtap_project/idtap-swift-wt/platform`. Adds an optional allow-listed
`redirect` to `/auth/desktop` so iPadOS can complete the flow. 13/13 in
`src/ts/tests/desktopAuth.test.ts`. **macOS needs no server change and works today.**

## Decisions worth knowing (nobody asked; recorded here per the brief)

- **Web routes, not `/api`.** `/api/*` wants a Google ID token as Bearer — that door is the
  Python client's. The desktop exchange hands out exactly the `sid` cookie's JWT, so a native
  app is a browser that keeps its own cookie jar.
- **URLSession's cookie store is disabled** (`httpCookieStorage = nil`,
  `httpShouldSetCookies = false`) and the `Cookie` header is set by hand, so the session
  token can never leak into a WKWebView or another host. The cost is that the sliding
  re-issue has to be caught manually — `Transport.absorbSetCookie` does it on every response.
- **`X-IDTAP-Client: web` on every request**, not just mutations. It is required on
  mutations and harmless elsewhere, and one code path is easier to keep right than two.
- **Query values are JSON literals.** `sortKey="title"` with the quotes, because the server
  `JSON.parse`s them. The mock server rejects unquoted values so a regression here fails a
  test instead of a production request.
- **Completeness by size, not by HTTP caching.** The server sends `no-store`, so there is no
  validator to trust: a cached file is confirmed with a `HEAD` Content-Length comparison. If
  the `HEAD` fails but a non-empty file is there, the cached copy wins — the iPad is supposed
  to work offline. `evict(audioID:)` is the escape hatch.
- **gunzip at download time**, not on open: the matrix is tens of megabytes and paying for it
  on every open would be visible.
- **zlib over the Compression framework**: `COMPRESSION_ZLIB` is raw deflate and would need
  the gzip header stripped by hand.
- **A state mismatch on the loopback is answered 400 and the listener stays up.** Anything on
  the machine can hit that port; a stray probe must not cancel a real sign-in.
- **Retries stop at HTTP status errors.** Only transport failures are retried (3 attempts,
  exponential backoff, `Range` resume). Asking a 404 again does not make it a 200.

## Not done

- `updateTranscription` is declared and implemented but only exercised against the mock. M4
  will need the ownership-gated sibling routes (`/updateTranscriptionTitle`,
  `/updateTranscriptionPermissions`, `/updateTranscriptionOwner`) too.
- No offline list cache. `TranscriptionSummary` is `Codable` so the app can persist the last
  list itself; deciding where that lives is the integrator's call.
- No `/getAllTranscriptionsOfAudioFile`, collections, audio events, or musicians — the app
  does not need them for M2/M3.
- The keychain test skips itself where the process has no usable keychain
  (`errSecMissingEntitlement` in CI); it does exercise the real item lifecycle locally.
