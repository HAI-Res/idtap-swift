# IDTAPAPI — handoff

Branch `pkg/api`. `swift build && swift test --filter IDTAPAPITests` → **98 tests, 0 failures.**

The swara.studio client: sign-in, the web routes the app reads and writes, an offline
list cache, and a media cache. No dependency on any other package in the repo, and nothing
in the test suite ever contacts the real server.

## What is real

| Piece | File | State |
|---|---|---|
| PKCE verifier / state / challenge | `PKCE.swift` | real, pinned to the server's validators |
| Loopback OAuth callback listener | `LoopbackListener.swift`, `MiniHTTP.swift` | real (NWListener) |
| macOS sign-in (browser + loopback + exchange) | `Client.swift`, `SystemBrowser.swift` | real |
| iPad sign-in (custom scheme) | `CustomSchemeSignIn.swift` | real; **needs server PR #50 merged** |
| Session cookie handling, sliding re-issue | `Transport.swift` | real |
| Keychain token storage | `TokenStore.swift` | real |
| `shared/authz.ts` port | `Authz.swift` | real, both permission shapes |
| Transcription list → `[TranscriptionSummary]` | `Documents.swift` | real, legacy shapes handled |
| Offline list cache + remembered user | `ListCache.swift` | real |
| `/getOneTranscription`, `/getRaagRule`, `/getAudioRecording` | `Client.swift` | real, raw `Data` |
| `/updateTranscription` | `Client.swift` | implemented, only tested against the mock |
| Saved display settings (5 routes) | `DisplaySettings.swift` | real |
| Recordings catalogue, transcriptions of a recording | `Recordings.swift` | real |
| Media download + cache + resume | `Download.swift`, `MediaCache.swift` | real |
| gunzip `spec_data.gz` → `spec_data.u8` | `Gzip.swift` | real (zlib) |

## The surface, in the order the app uses it

```swift
let client = IDTAPClient()                       // defaults to https://swara.studio
await client.restoreSession()                    // at launch; cheap, clears a dead token
try await client.signIn()                        // loopback on macOS, idtap:// on iOS
await client.signOut()

try await client.transcriptions()                // [TranscriptionSummary], persisted for offline
try await client.transcriptionsAllowingCache()   // same, falling back to the cache when offline
client.cachedTranscriptions()                    // the cached copy alone, no network
client.cachedTranscriptionList()                 // …with its fetchedAt, for a "last updated" line

try await client.audioRecordings()               // [RecordingSummary] — the whole collection
try await client.transcriptionsOfRecording(audioID:)

try await client.transcriptionJSON(id:)          // raw Data for IDTAPCore
try await client.ragaRulesJSON(name:)
try await client.audioRecordingJSON(id:)
try await client.updateTranscription(pieceJSON:) // M4

try await client.savedDisplaySettings()          // [DisplaySettingsSummary], isDefault resolved
try await client.savedDisplaySettingsJSON()      // the raw presets, for the display panel
try await client.saveDisplaySettings(_:)         // append one preset (raw JSON object)
try await client.updateDisplaySettings(uniqueId:settingsJSON:)
try await client.defaultDisplaySettingsID()
try await client.setDefaultDisplaySettingsID(_:)

try await client.media(audioID:progress:)        // MediaBundle of local file URLs
```

## What the integrator needs to know

- **The client is not thread-safe.** `currentUser` and the token are mutated without a lock.
  Drive it from one place (a `@MainActor` view model); it is `@unchecked Sendable`, so that
  is not enforced by the compiler.
- **`signIn()` picks its transport by platform** — loopback on macOS, `idtap://auth/callback`
  on iOS. Override with `client.signInTransport`. On iOS the app must declare the scheme in
  Info.plist (`CFBundleURLTypes` → `CFBundleURLSchemes` → `["idtap"]`) **and PR #50 must be
  deployed**; until then iPad sign-in gets a 400 from `/auth/desktop`.
- **Raw `Data` on purpose** for transcription / raga / recording documents and for display
  settings presets: the contract fixtures and the web app are the authority on those shapes,
  and a second decoder here would only drift. Lists are decoded, because `canEdit` has to be
  computed somewhere.
- **`preferredAudioFormat`** (`.opus` default) switches the media route to `.mp3` / `.wav`.
- **`MediaBundle.specBytesURL`** is the gunzipped uint8 matrix (`spec_data.u8`), written once
  at download time. The canvas should read that, not the `.gz`. Dimensions from
  `specShapeURL` (`{"shape":[rows, cols]}`).
- **Cache location** `~/Library/Caches/studio.swara.idtap/media/`, same expression inside the
  app container on iOS. `<that>/_lists/` holds the offline list and the remembered user.
  `cache.evict(audioID:)` / `evictAll()` / `totalBytes()` back a "clear downloads" affordance.
- **`Package.swift`**: `IDTAPAPI` carries `exclude: ["HANDOFF.md"]` and
  `linkerSettings: [.linkedLibrary("z")]`, and there is an `IDTAPAPISmoke` **executable
  target with no product**. The other three packages still emit an "unhandled file" warning
  for their own HANDOFF.md — the same one-line `exclude:` fixes each, but they are not mine
  to edit.

### Interface additions (all additive; nothing renamed or removed)

`IDTAPClientProtocol` is unchanged. `TranscriptionSummary` gained `canView`, `dateCreated`,
`durTot`, `ownerName`, `soloist`, `soloInstrument`, `location`; `SessionUser` gained `sub`;
`MediaBundle` gained `specBytesURL` — all defaulted, so the original initialisers still
compile. New types: `RecordingSummary`, `RecordingMusician`, `DisplaySettingsSummary`,
`CachedTranscriptionList`, `AudioFormat`, `ExplicitPermissions`, `PermissionsField`,
`Permissioned`, `Authz`, `PKCE`, `Transport`, `MediaCache`, `TokenStore`.

## Manual smoke against the real server

```
swift run IDTAPAPISmoke --signin            # opens a browser; Jon completes Google sign-in
swift run IDTAPAPISmoke                     # reuses the keychain token, lists transcriptions
swift run IDTAPAPISmoke --media <audioID>   # downloads one recording's media
swift run IDTAPAPISmoke --signout
swift run IDTAPAPISmoke --base http://localhost:3000
```

Signing in opens a browser, so it is opt-in behind `--signin`. **This has still not been run
against swara.studio** — it needs Jon at the browser. Everything below the browser leg is
covered by the mock-server tests.

## Server PR

<https://github.com/HAI-Res/idtap-platform/pull/50> — `feat(auth): allow-listed custom-scheme
redirect for native sign-in`, branch `feat/native-auth-redirect`, worktree
`~/Documents/2026/idtap_project/idtap-swift-wt/platform`. Adds an optional allow-listed
`redirect` to `/auth/desktop` so iPadOS can complete the flow. 13/13 in
`src/ts/tests/desktopAuth.test.ts`. **macOS needs no server change and works today.**

## Decisions worth knowing

- **Web routes, not `/api`.** `/api/*` wants a Google ID token as Bearer — that door is the
  Python client's. The desktop exchange hands out exactly the `sid` cookie's JWT, so a native
  app is a browser that keeps its own cookie jar.
- **URLSession's cookie store is disabled** and the `Cookie` header is set by hand, so the
  session token can never leak into a WKWebView or another host. The cost is that the sliding
  re-issue has to be caught manually — `Transport.absorbSetCookie` does it on every response.
- **`X-IDTAP-Client: web` on every request**, not just mutations. Required on mutations,
  harmless elsewhere, and one code path is easier to keep right than two.
- **Query values are JSON literals — on `/getAllTranscriptions` only.** `sortKey="title"`
  with the quotes, because that route `JSON.parse`s them. `/getAllTranscriptionsOfAudioFile`
  and `/getRaagRule` read `req.query` directly and take plain strings. The mock server
  rejects the wrong form on each, so a regression fails a test rather than a request.
- **Completeness by size, not by HTTP caching.** The server sends `no-store`, so there is no
  validator to trust: a cached file is confirmed with a `HEAD` Content-Length comparison. If
  the `HEAD` fails but a non-empty file is there, the cached copy wins — the iPad is supposed
  to work offline. `evict(audioID:)` is the escape hatch.
- **gunzip at download time**, not on open: the matrix is tens of megabytes.
- **zlib over the Compression framework**: `COMPRESSION_ZLIB` is raw deflate and would need
  the gzip header stripped by hand.
- **A state mismatch on the loopback is answered 400 and the listener stays up.** Anything on
  the machine can hit that port; a stray probe must not cancel a real sign-in. A callback that
  arrives *before* the app is waiting is held rather than dropped — the redirect can beat the
  caller into `waitForCallback`.
- **Retries stop at HTTP status errors.** Only transport failures are retried (3 attempts,
  exponential backoff, `Range` resume). Asking a 404 again does not make it a 200.
- **The offline list cache is keyed by server AND user.** `canEdit` is computed against
  whoever was signed in; handing one account's list to another would show edit affordances
  the server refuses and titles the new account cannot see. Only transport failures may be
  answered from it (`IDTAPClient.shouldFallBackToCache(after:)`) — a 401/403 must not let a
  revoked user keep browsing.
- **`restoreSession()` falls back to the last remembered user when the failure is
  transport-level.** Without it an offline cold launch has a token, a full media cache, and no
  uid with which to find its own cached list. The server stays the authority: the next
  successful `/session/me` overwrites it, and a 401 or a logout forgets it.
- **List-cache dates keep their milliseconds.** `JSONEncoder.dateEncodingStrategy = .iso8601`
  silently truncates them, which made the round trip lossy against Mongo's `dateModified`.
- **`/getAllAudioRecordingMetadata` is unfiltered** — no permission clause at all, it projects
  the whole collection. `RecordingSummary.canView` marks the rows `/getAudioRecording` will
  refuse. Note also that `/getAllTranscriptionsOfAudioFile` filters on owner-or-legacy-public
  and does **not** honour `explicitPermissions`, so it can hide a transcription that
  `/getAllTranscriptions` shows.

## Not done

- **Nothing has been run against the real swara.studio.** That needs Jon at the browser.
- `updateTranscription` is implemented but only exercised against the mock. M4 will also want
  the ownership-gated siblings (`/updateTranscriptionTitle`, `/updateTranscriptionPermissions`,
  `/updateTranscriptionOwner`) and `/deleteDisplaySettings`, none of which are here.
- No offline cache for recordings or display settings — only the transcription list.
- No collections, audio events, musicians, or query-saving routes.
- The keychain test skips itself where the process has no usable keychain
  (`errSecMissingEntitlement` in CI); it exercises the real item lifecycle locally.
- One unreproduced test failure was seen once, immediately after a merge, and did not recur in
  ~35 subsequent runs; the failing case was not captured. Most likely an ephemeral-port
  collision in one of the NWListener tests. Worth knowing if CI ever flakes.
