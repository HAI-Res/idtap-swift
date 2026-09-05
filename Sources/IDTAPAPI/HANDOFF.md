# IDTAPAPI — handoff

Branch `pkg/api`. `swift build && swift test --filter IDTAPAPITests` → **126 tests, 0 failures.**

The swara.studio client: sign-in, the web routes the app reads and writes, library
management, an offline list cache, and a media cache. No dependency on any other package in
the repo, and nothing in the test suite ever contacts the real server.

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
| Raw document fetches, `/updateTranscription` | `Client.swift` | real |
| Create / clone / retitle / re-own / delete | `Library.swift` | real |
| `PermissionsUpdate` | `Library.swift` | real |
| Saved display settings (6 routes) | `DisplaySettings.swift`, `Library.swift` | real |
| Recordings catalogue, transcriptions of a recording | `Recordings.swift` | real |
| Collections | `Collections.swift` | real |
| Media download + cache + resume | `Download.swift`, `MediaCache.swift` | real |
| gunzip `spec_data.gz` → `spec_data.u8` | `Gzip.swift` | real (zlib) |

## The surface

```swift
let client = IDTAPClient()                       // defaults to https://swara.studio
await client.restoreSession()                    // at launch; cheap, clears a dead token
try await client.signIn()                        // loopback on macOS, idtap:// on iOS
await client.signOut()

// reading
try await client.transcriptions()                // [TranscriptionSummary], persisted for offline
try await client.transcriptionsAllowingCache()   // …falling back to the cache when offline
client.cachedTranscriptions() / cachedTranscriptionList()
try await client.audioRecordings()               // [RecordingSummary] — the whole collection
try await client.transcriptionsOfRecording(audioID:)
try await client.transcriptionJSON(id:)          // raw Data for IDTAPCore
try await client.ragaRulesJSON(name:)
try await client.audioRecordingJSON(id:)
try await client.media(audioID:progress:)        // MediaBundle of local file URLs

// writing a piece
try await client.insertNewTranscription(pieceJSON:)   -> new id
try await client.cloneTranscription(id:title:legacyPermissions:permissions:) -> new id
try await client.updateTranscription(pieceJSON:)      // the editor's save
try await client.deleteTranscription(id:)             // OWNER only

// metadata and sharing
try await client.updateTranscriptionTitle(id:title:)                  // needs EDIT
try await client.updateTranscriptionVisibility(id:permissions:)       // OWNER; explicitPermissions
try await client.updateTranscriptionPermissions(id:legacyPermissions:) // OWNER; legacy string
try await client.updateTranscriptionOwner(transcriptionID:newOwnerID:originalOwnerID:name:givenName:familyName:)

// collections
try await client.collections()                   // every collection; canEdit says what is actionable
try await client.editableCollections()           // what an "add to…" menu should offer
try await client.addTranscription(_:toCollection:)
try await client.removeTranscription(_:fromCollection:)

// display presets
try await client.savedDisplaySettings()          // [DisplaySettingsSummary], isDefault resolved
try await client.savedDisplaySettingsJSON()
try await client.saveDisplaySettings(_:)         // append one preset (raw JSON object)
try await client.updateDisplaySettings(uniqueId:settingsJSON:)
try await client.deleteDisplaySettings(uniqueId:)
try await client.defaultDisplaySettingsID() / setDefaultDisplaySettingsID(_:)
```

## Permissions: read this before wiring buttons

`canEdit` / `canView` on a summary are **UI hints** computed with `Authz`, the port of
`shared/authz.ts`. The server re-checks everything; these exist so a button can be greyed out
instead of failing. Which right each route needs is **not** uniform:

| Route | Needs |
|---|---|
| `updateTranscriptionTitle` | edit |
| `updateTranscription` (save) | edit |
| `addTranscription(_:toCollection:)` | edit **on the collection** — the transcription's owner is irrelevant |
| `updateTranscriptionVisibility` | ownership |
| `updateTranscriptionPermissions` | ownership |
| `updateTranscriptionOwner` | ownership |
| `deleteTranscription` | ownership — **edit rights are not enough** |
| `cloneTranscription` | view on the original; the copy is owned by the cloner |

**Two `permissions` fields, two routes.** `/updateTranscriptionPermissions` writes the
*legacy string* (`"Public"` / `"Publicly Editable"` / `"Private"`).
`updateTranscriptionVisibility` writes the *current* `explicitPermissions` object, and goes
through `/updateVisibility` — a different route, which is why it is named for what it writes.
Use `PermissionsUpdate` (`.private`, `.publiclyViewable`, `grantEdit`, `grantView`, `revoke`)
for the current model; `grantEdit` drops the user from `view`, because `canEdit` already
implies `canView`.

## What the integrator needs to know

- **The client is not thread-safe.** `currentUser` and the token are mutated without a lock.
  Drive it from one place (a `@MainActor` view model); it is `@unchecked Sendable`, so that
  is not enforced by the compiler.
- **`signIn()` picks its transport by platform** — loopback on macOS, `idtap://auth/callback`
  on iOS. Override with `client.signInTransport`. On iOS the app must declare the scheme in
  Info.plist (`CFBundleURLTypes` → `CFBundleURLSchemes` → `["idtap"]`) **and PR #50 must be
  deployed**; until then iPad sign-in gets a 400 from `/auth/desktop`.
- **Raw `Data` on purpose** for transcription / raga / recording documents and display
  presets: the contract fixtures and the web app are the authority on those shapes, and a
  second decoder here would only drift. Lists are decoded, because `canEdit` has to be
  computed somewhere.
- **Insert and clone return the new id** rather than a driver result, so the caller can open
  what it just made. A response without an `insertedId` is an error here, not later.
- **`preferredAudioFormat`** (`.opus` default) switches the media route to `.mp3` / `.wav`.
- **`MediaBundle.specBytesURL`** is the gunzipped uint8 matrix (`spec_data.u8`), written once
  at download time. The canvas should read that, not the `.gz`. Dimensions from
  `specShapeURL` (`{"shape":[rows, cols]}`).
- **Cache location** `~/Library/Caches/studio.swara.idtap/media/`, same expression inside the
  app container on iOS. `<that>/_lists/` holds the offline list and the remembered user.
  `cache.evict(audioID:)` / `evictAll()` / `totalBytes()` back a "clear downloads" affordance.

### Interface additions (all additive; nothing renamed or removed)

`IDTAPClientProtocol` is unchanged. `TranscriptionSummary` gained `canView`, `dateCreated`,
`durTot`, `ownerName`, `soloist`, `soloInstrument`, `location`; `SessionUser` gained `sub`,
`givenName`, `familyName`; `MediaBundle` gained `specBytesURL` — all defaulted, so the
original initialisers still compile. New types: `PermissionsUpdate`, `WriteResult`,
`CollectionSummary`, `RecordingSummary`, `RecordingMusician`, `DisplaySettingsSummary`,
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
against swara.studio** — it needs Jon at the browser. The smoke tool only exercises reads; it
does not create, clone or delete anything.

## Server PR

<https://github.com/HAI-Res/idtap-platform/pull/50> — `feat(auth): allow-listed custom-scheme
redirect for native sign-in`, branch `feat/native-auth-redirect`, worktree
`~/Documents/2026/idtap_project/idtap-swift-wt/platform`. 13/13 in
`src/ts/tests/desktopAuth.test.ts`. **macOS needs no server change and works today.**

## Decisions worth knowing

- **Web routes, not `/api`.** `/api/*` wants a Google ID token as Bearer — that door is the
  Python client's. The desktop exchange hands out exactly the `sid` cookie's JWT, so a native
  app is a browser that keeps its own cookie jar.
- **URLSession's cookie store is disabled** and the `Cookie` header is set by hand, so the
  session token can never leak into a WKWebView or another host. The cost is that the sliding
  re-issue has to be caught manually — `Transport.absorbSetCookie` does it on every response.
- **`X-IDTAP-Client: web` on every request**, not just mutations. Required on mutations
  (including the DELETEs), harmless elsewhere, and one code path beats two.
- **Query encoding differs per route.** `/getAllTranscriptions` `JSON.parse`s its query
  values, so they are JSON literals (`sortKey="title"`, quotes included).
  `/getAllTranscriptionsOfAudioFile` and `/getRaagRule` read `req.query` directly and take
  plain strings. The mock rejects the wrong form on each, so a regression fails a test.
- **Two routes take a JSON body on a DELETE** (`/oneTranscription`, `/deleteDisplaySettings`),
  hence `Transport.deleteJSON`.
- **Completeness by size, not by HTTP caching.** The server sends `no-store`, so there is no
  validator to trust: a cached file is confirmed with a `HEAD` Content-Length comparison. If
  the `HEAD` fails but a non-empty file is there, the cached copy wins — the iPad is supposed
  to work offline. `evict(audioID:)` is the escape hatch.
- **gunzip at download time**, not on open: the matrix is tens of megabytes.
- **zlib over the Compression framework**: `COMPRESSION_ZLIB` is raw deflate and would need
  the gzip header stripped by hand.
- **A state mismatch on the loopback is answered 400 and the listener stays up.** Anything on
  the machine can hit that port; a stray probe must not cancel a real sign-in. A callback that
  arrives *before* the app is waiting is held rather than dropped.
- **Retries stop at HTTP status errors.** Only transport failures are retried (3 attempts,
  exponential backoff, `Range` resume). Asking a 404 again does not make it a 200.
- **The offline list cache is keyed by server AND user.** `canEdit` is computed against
  whoever was signed in; handing one account's list to another would show edit affordances
  the server refuses and titles the new account cannot see. Only transport failures may be
  answered from it (`IDTAPClient.shouldFallBackToCache(after:)`) — a 401/403 must not let a
  revoked user keep browsing.
- **`restoreSession()` falls back to the last remembered user when the failure is
  transport-level.** Without it an offline cold launch has a token, a full media cache, and no
  uid with which to find its own cached list. The next successful `/session/me` overwrites it;
  a 401 or a logout forgets it.
- **List-cache dates keep their milliseconds.** `JSONEncoder.dateEncodingStrategy = .iso8601`
  truncates them, which made the round trip lossy against Mongo's `dateModified`.

## Server behaviours worth not rediscovering

- **`/getAllAudioRecordingMetadata` is unfiltered** — no permission clause, it projects the
  whole collection. `RecordingSummary.canView` marks the rows `/getAudioRecording` refuses.
- **`/getAllCollections` is unfiltered too.** `/getEditableCollections` is the gated one, and
  answers `[]` rather than 401 when signed out.
- **`/getAllTranscriptionsOfAudioFile` does not honour `explicitPermissions`** — it filters on
  owner-or-legacy-public only, so it can hide a transcription that `/getAllTranscriptions`
  shows. Worth knowing before building "other transcriptions of this recording" UI on it.
- **`/getSavedSettings` and `/getDefaultSettings` answer `[]` and a hard-coded id when signed
  out**, not 401. `DisplaySettings.builtInDefaultID` is that id.
- **A collection's `permissions` is an object** (`{view, edit, publicView}`) where a
  transcription's is a legacy string — the same field name, two shapes. `shared/authz.ts`'s
  `canView` does not consult a collection's `publicView`, so `CollectionSummary.canView` ORs
  it in; nothing server-side gates reading a collection anyway.
- **`insertNewTranscription` stamps the owner from the session**, overwriting any `userID` in
  the body.

## Not done

- **Nothing has been run against the real swara.studio.** That needs Jon at the browser.
- No offline cache for recordings, collections or display presets — only the transcription
  list.
- Collections can be listed and added to, but not created, renamed, deleted or re-shared
  (`/createCollection`, `/updateCollection`, and the audio-event/recording membership routes).
- No audio events, musicians, saved queries, excel/json export, or instrumentation editing.
- `updateTranscriptionOwner` needs the new owner's uid and display name; there is no user
  lookup here (`/allUsers`, `/nameFromUserID` are unimplemented), so the caller must supply
  them.
- The keychain test skips itself where the process has no usable keychain
  (`errSecMissingEntitlement` in CI); it exercises the real item lifecycle locally.
- One unreproduced test failure was seen once, several sessions ago, immediately after a
  merge, and has not recurred in ~40 runs since; the failing case was not captured. Most
  likely an ephemeral-port collision in one of the NWListener tests.
