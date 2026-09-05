# IDTAPAPI — handoff

Branch `pkg/api`. `swift build && swift test --filter IDTAPAPITests` → **155 tests, 0 failures.**

> **⚠️ PAUSED MID-STEP.** Audio events and the catalogues (`AudioEvents.swift`,
> `Catalogues.swift`) are written and compile, and the mock server has their routes, but
> **they have no tests at all** — the 155 above do not touch them. Read
> "[Audio events and catalogues: written, unverified](#audio-events-and-catalogues-written-unverified)"
> before merging or building on that surface.

The swara.studio client: sign-in, every web route the app reads or writes, library and
collection management, recording upload, an offline list cache, and a media cache. No
dependency on any other package in the repo, and nothing in the test suite ever contacts the
real server.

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
| User lookup | `Users.swift` | real |
| Saved display settings (6 routes) | `DisplaySettings.swift`, `Library.swift` | real |
| Recordings catalogue | `Recordings.swift` | real |
| Collections: list, CRUD, membership | `Collections.swift` | real |
| Recording upload (multipart, streamed) | `Upload.swift`, `Multipart.swift` | real |
| Audio events (list, register, edit, delete) | `AudioEvents.swift` | **compiles, UNTESTED** |
| Catalogues (musicians, ragas, locations…) | `Catalogues.swift` | **compiles, UNTESTED** |
| Spectrogram / melograph jobs + polling | `Upload.swift` | real |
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
try await client.transcriptionJSON(id:) / ragaRulesJSON(name:) / audioRecordingJSON(id:)
try await client.media(audioID:progress:)        // MediaBundle of local file URLs

// writing a piece
try await client.insertNewTranscription(pieceJSON:)                          -> new id
try await client.cloneTranscription(id:title:legacyPermissions:permissions:)  -> new id
try await client.updateTranscription(pieceJSON:)      // the editor's save
try await client.deleteTranscription(id:)             // OWNER only

// metadata and sharing
try await client.updateTranscriptionTitle(id:title:)                   // needs EDIT
try await client.updateTranscriptionVisibility(id:permissions:)        // OWNER; explicitPermissions
try await client.updateTranscriptionPermissions(id:legacyPermissions:) // OWNER; legacy string
try await client.updateTranscriptionOwner(transcriptionID:newOwnerID:originalOwnerID:name:givenName:familyName:)

// people
try await client.users()                         // [UserSummary], sorted by display name
try await client.userName(id:)
try await client.transferTranscription(_:to:from:)   // lookup + re-own in one step

// collections
try await client.collections() / editableCollections()
try await client.createCollection(_:)            -> new id
try await client.updateCollection(id:changes:)   // needs EDIT
try await client.deleteCollection(id:)           // OWNER only
try await client.addTranscription(_:toCollection:) / removeTranscription(_:fromCollection:)
try await client.addRecording(_:toCollection:)   / removeRecording(_:fromCollection:)
try await client.addAudioEvent(_:toCollection:)  / removeAudioEvent(_:fromCollection:)

// uploading a recording
try await client.uploadRecording(fileURL:attachment:mimeType:timeout:progress:) -> UploadedRecording
try await client.makeSpectrograms(recordingID:saEstimate:)
try await client.makeMelograph(recordingID:saEstimate:)
try await client.spectrogramExists(recordingID:) / melographExists(recordingID:)
try await client.waitForArtefact(_:recordingID:timeout:pollInterval:toleratedFailures:onPoll:)

// display presets
try await client.savedDisplaySettings() / savedDisplaySettingsJSON()
try await client.saveDisplaySettings(_:) / updateDisplaySettings(uniqueId:settingsJSON:)
try await client.deleteDisplaySettings(uniqueId:)
try await client.defaultDisplaySettingsID() / setDefaultDisplaySettingsID(_:)
```

## Permissions: read this before wiring buttons

`canEdit` / `canView` on a summary are **UI hints** computed with `Authz`, the port of
`shared/authz.ts`. The server re-checks everything; these exist so a button can be greyed out
instead of failing. Which right each route needs is **not** uniform:

| Route | Needs |
|---|---|
| `updateTranscriptionTitle`, `updateTranscription` (save) | edit |
| `updateTranscriptionVisibility` / `…Permissions` / `…Owner` | ownership |
| `deleteTranscription` | ownership — **edit is not enough** |
| `cloneTranscription` | view on the original; the copy is owned by the cloner |
| `updateCollection` | edit **on the collection** |
| `deleteCollection` | ownership of the collection |
| all six `add…`/`remove…ToCollection` | edit **on the collection**, never on the member |
| `uploadRecording(.addToExisting)` | edit on that **audio event** |
| `uploadRecording(.createNew)` | nothing — it upserts an event owned by the uploader |

**Two `permissions` fields, two routes.** `/updateTranscriptionPermissions` writes the
*legacy string* (`"Public"` / `"Publicly Editable"` / `"Private"`).
`updateTranscriptionVisibility` writes the *current* `explicitPermissions` object, and goes
through `/updateVisibility`. Use `PermissionsUpdate` (`.private`, `.publiclyViewable`,
`grantEdit`, `grantView`, `revoke`) for the current model; `grantEdit` drops the user from
`view`, because `canEdit` already implies `canView`. A **collection's** `permissions` is the
object shape, so `PermissionsUpdate` is the right type there too — same field name, two
meanings.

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
- **Insert, clone and create-collection return the new id** rather than a driver result, so
  the caller can open what it just made. A response without an `insertedId` is an error here.
- **Upload is streamed from disk**, not buffered: the multipart envelope is written to a temp
  file and sent with `uploadTask(with:fromFile:)`. `progress` reports bytes sent and reaches
  1.0 well before the call returns, because the server then runs `process_audio.py` before
  answering. Budget ten minutes (the default) or more.
- **`waitForArtefact` is bounded on purpose.** It stops at its deadline, tolerates a few
  transport blips, and aborts immediately on 401/403. Do not replace it with an unbounded
  loop: repeated failed requests with a bad credential are how an IP gets rate-limited.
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
`UserSummary`, `CollectionSummary`, `CollectionDraft`, `RecordingSummary`,
`RecordingMusician`, `DisplaySettingsSummary`, `CachedTranscriptionList`,
`AudioEventAttachment`, `UploadedRecording`, `AudioUpload`, `UploadError`, `AudioFormat`,
`ExplicitPermissions`, `PermissionsField`, `Permissioned`, `Authz`, `PKCE`, `Transport`,
`MediaCache`, `TokenStore`.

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
never creates, uploads, clones or deletes anything.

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
  (including the DELETEs and the upload), harmless elsewhere, and one code path beats two.
- **Query encoding differs per route.** `/getAllTranscriptions` and `/nameFromUserID`
  `JSON.parse` their query values, so those are JSON literals — quotes on the wire.
  `/getAllTranscriptionsOfAudioFile`, `/getRaagRule`, `/verifySpectrogram` read `req.query`
  directly and take plain strings. The mock rejects the wrong form, so a regression fails a
  test rather than a production request.
- **Two routes take a JSON body on a DELETE** (`/oneTranscription`, `/deleteDisplaySettings`,
  and `/deleteCollection` makes three), hence `Transport.deleteJSON`.
- **The upload MIME type is validated client-side first.** The server does
  `getSuffix(mimetype)!` with no fallback branch, so an unsupported type is written as
  `<id>undefined` rather than refused — a silent corruption we refuse locally instead.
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
  answered from it (`IDTAPClient.shouldFallBackToCache(after:)`).
- **`restoreSession()` falls back to the last remembered user when the failure is
  transport-level.** Without it an offline cold launch has a token, a full media cache, and no
  uid with which to find its own cached list. The next successful `/session/me` overwrites it;
  a 401 or a logout forgets it.
- **List-cache dates keep their milliseconds.** `JSONEncoder.dateEncodingStrategy = .iso8601`
  truncates them, which made the round trip lossy against Mongo's `dateModified`.
- **`CollectionDraft` sends only what was set**, because `/updateCollection` `$set`s the whole
  body and an absent-but-defaulted field would blank the stored value.

## Server behaviours worth not rediscovering

- **Unfiltered list routes** — no permission clause at all, and they return everything in the
  collection: `/getAllAudioRecordingMetadata`, `/getAllCollections`, `/allUsers`.
  `canView` / `canEdit` on the summaries mark what the per-item routes will actually serve.
  `/allUsers` additionally needs no session and returns whole user documents, emails included.
- **`/getEditableCollections`, `/getSavedSettings` and `/getDefaultSettings` answer `[]` (or a
  hard-coded id) when signed out**, not 401. `DisplaySettings.builtInDefaultID` is that id.
- **`/getAllTranscriptionsOfAudioFile` does not honour `explicitPermissions`** — it filters on
  owner-or-legacy-public only, so it can hide a transcription that `/getAllTranscriptions`
  shows.
- **A collection's `permissions` is an object** where a transcription's is a legacy string.
  `shared/authz.ts`'s `canView` does not consult a collection's `publicView`, so
  `CollectionSummary.canView` ORs it in; nothing server-side gates reading a collection.
- **`insertNewTranscription` and `/createCollection` stamp the owner from the session**,
  overwriting anything in the body.
- **`/newUploadFile` answers `{status: false, message: …}` inside a 200** when no file
  arrived — a refusal that would otherwise read as success.
- **`/newUploadFile` already triggers a melograph and spectrogram-data run itself.**
  `makeSpectrograms` / `makeMelograph` are for re-running after the sa estimate is corrected,
  which is the usual reason — the spectrogram's axis is drawn relative to sa.

## Audio events and catalogues: written, unverified

Work was paused part-way through this step. What exists:

**Implemented and compiling, with mock-server routes, but NOT covered by a single test:**

- `AudioEvents.swift` — `audioEvents()` / `audioEventsJSON()` (`AudioEventSummary` with its
  tracks as `[AudioEventRecording]`), `initializeAudioEvent(name:eventType:)`,
  `saveAudioMetadata(id:updates:addMusicians:)`, `updateAudioRecording(id:updates:audioEventID:trackIndex:)`,
  `updateSaEstimate(audioEventID:trackIndex:recordingID:saEstimate:verified:octaveOffset:)`,
  `deleteRecording(id:)`, `deleteAudioEvent(id:)`, `cleanEmptyAudioEvent(id:timeout:)`,
  plus `RecordingDate` and `RecordingLocation`.
- `Catalogues.swift` — `musicians()`, `sortedMusicians(verbose:)`, `gharanas()`,
  `ragaNames()`, `instrumentNames(melodyOnly:)`, `eventTypeNames()`,
  `performanceSectionNames()`, `locationCatalogue()`, and the five `add…` writes.
  Types: `Musician`, `MusicianDraft`, `Gharana`, `LocationCatalogue`.
- `MockServer` gained all of those routes, reproducing the server's behaviour including the
  `/cleanEmptyDoc` hang described below.
- `Recordings.swift` was refactored: the `musicians` / `raags` object decoding moved into a
  shared `MusicianTable` so the soloist-first ordering cannot drift between an
  audioRecordings document and the copy nested in an audio event. **That refactor IS covered**
  — the nine `RecordingsTests` still pass.

**So: treat everything in those two files as a first draft.** The decoders in particular have
never been run against even a fixture — `AudioEventDocument`, `Musician` (whose document keys
have spaces and title case), and `LocationCatalogue` are exactly the kind of hand-written
decoding that is wrong until a test says otherwise.

**What is missing to finish the step:** a test file per file, in the shape of the existing
ones — mapping a fixture document to a summary, the owner-vs-editor 403s
(`saveAudioMetadata` and `updateSaEstimate` need edit on the EVENT; `deleteRecording` and
`deleteAudioEvent` need ownership), the track-renumbering `deleteRecording` triggers, and the
two different shapes `/getSortedMusicians` returns depending on `verbose`.

### Two server findings from this step, worth acting on independently

1. **`/updateAudioEvent` does not exist.** The route that writes an audio event's own fields
   is `/saveAudioMetadata` (`{_id, updates, addMusicians}`), which `$set`s `updates` verbatim
   and **upserts** — an id that is not there creates a document rather than 404ing. It also
   reads `addMusicians.length` with no guard, so omitting that key is a 500; the client
   always sends an array.

2. **`/cleanEmptyDoc` never answers unless it deletes.** `if (Object.keys(result).length <= 2)
   { … res.json(…) }` has no `else` branch (server.ts:1273-1288), so for any document it
   considers non-empty the request simply hangs until the server's own 10-minute timeout.
   Worse, a freshly initialised event has three keys once `_id` is projected away
   (`userID`, `permissions`, `explicitPermissions`), so the "user backed out of the upload
   form" case this route exists for **may never fire at all**. `cleanEmptyAudioEvent` works
   around it with a short timeout and reads a timeout as "not empty, nothing done" — but the
   real fix is a server PR adding the `else`, which has NOT been written.

## Not done

- **Nothing has been run against the real swara.studio.** That needs Jon at the browser, and
  no write path — save, upload, clone, delete — has been exercised against it at all.
- No offline cache for recordings, collections, users or display presets — only the
  transcription list.
- Audio events and the catalogues are written but UNTESTED — see the section above.
- No saved queries, excel/json export, or instrumentation editing.
- `/getGharana` (one musician's gharana) is not wrapped; `gharanas()` and `musicians()`
  between them cover it.
- `updateTranscriptionOwner` needs the new owner's uid and name; `transferTranscription`
  fills that from a `UserSummary`, but there is no search — `users()` returns everyone and the
  UI must filter.
- The keychain test skips itself where the process has no usable keychain
  (`errSecMissingEntitlement` in CI); it exercises the real item lifecycle locally.
- One unreproduced test failure was seen once, several sessions ago, immediately after a
  merge, and has not recurred in ~45 runs since; the failing case was not captured. Most
  likely an ephemeral-port collision in one of the NWListener tests.
