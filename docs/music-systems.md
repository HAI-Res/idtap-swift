# Music systems: labelling a transcription with its tradition

Status: design note, 2026-11-11, session "app · music systems"; revised 2026-11-13 after
Raymond's first comments (no field = plain Western; systems have subtypes). No code yet. Waiting
for Raymond's review; the parts marked **Jon** need his agreement because the file format is shared
with swara.studio.

## Summary

- A transcription can carry a **music system**, chosen from a tree: a top-level system
  (Hindustani, Cantonese, Kurdish) with **subtypes** under it (e.g. Cantonese → opera, Cantopop).
  The top level sets what is broadest, above all the sung language and its syllables; a subtype
  inherits that and sets or overrides the narrower things. Together they decide four things: the
  **pitch set** (the notes and their tuning in cents), the **syllable inventory**, the **section
  and phrase labels**, and the **metre presets**.
- **No music system is the default** (Raymond, 2026-11-13): a file without the field is plain,
  "normal Western": 12-TET note names, no tradition-specific syllables or labels.
- The pitch set of a single piece is still written as the existing `raga` object, so the web can
  open and play every file. The current format already stores any ratio per note, so a Kurdish
  mode with a neutral third, or a Cantonese yifan scale, fits as long as the mode has at most
  twelve notes per octave and at most two on each of seven degrees. Only the labels ("sa",
  "re♭") are wrong for other traditions, and the new field carries the right ones.
- The new information goes in one new top-level field, `musicSystem`. **Consequence to
  handle:** every existing transcription is Hindustani in practice and has no field, so under
  the new default it would turn "Western" (sargam labels become note names). The existing pieces
  should be stamped `hindustani` once, before the app starts showing plain pieces differently
  (section 3).
- The definitions (pitch sets, syllables, section labels) live in **data files** in the repo,
  one per top-level system with its subtypes inside, read by the app at start-up. Hindustani's
  is generated from today's tables, so nothing about it changes.
- Transcribe: the model was trained on Hindustani vocals only. Its pitch output is not tied to a
  raga (Sa plus an offset in ⅓-semitone steps), so it can run on other traditions, but its
  accuracy there is unmeasured, and the Sa estimate and the vowel are Hindustani assumptions. The
  app should allow it with a clear "trained on Hindustani singing" note, and keep those runs as
  labelled training pairs.
- First PRs are small and keep existing pieces looking the same: the field, then stamping
  existing pieces Hindustani, then the Hindustani data file, then plain-Western labels and the
  two new systems.

Before anything is built, Raymond (and whoever in the lab knows these repertoires) needs to say
**which** Cantonese and Kurdish music is meant. See "Open questions".

## 1. What "style" means here

### A tree of systems and subtypes, with nothing as the default

The brief asks whether "style" is a tradition or a genre. Raymond's answer (2026-11-13): a
system has **subtypes**, and the sung language is more general than the tradition or genre. So
the label is a path in a tree, and the language sits at the top of it:

```
(none) ─ plain Western: 12-TET note names, no syllable tables, generic section labels
Hindustani ── language Hindi/Urdu; sargam; ragas
  ├─ khyal, dhrupad, thumri, ghazal, …   (today: section labels under "Composition Type")
Cantonese ── language Cantonese (Yue): Jyutping syllables with tones
  ├─ Cantonese opera                     gongche degrees, its modes (to confirm)
  └─ Cantopop                            12-TET Western scales
Kurdish ── language Kurdish
  ├─ Kurmanji / Sorani                   which alphabet and vowel table (to confirm)
  └─ dengbêj, strophic song, …           maqam-type modes, section labels (to confirm)
```

How it works:
- Each node can set any of: language and syllable inventory, pitch-set family and its labels,
  section and phrase labels, metre presets, instruments offered first.
- A node inherits whatever it doesn't set from its parent, and the root is the plain Western
  default. So "Cantonese opera" gets Cantonese syllables from "Cantonese" and sets its own pitch
  sets; "Cantopop" gets the same syllables and keeps Western pitches.
- The user picks one node; picking just the top level is fine.
- The tree above is my first guess at the subtypes, for Raymond and the lab to correct.

Language belongs high in the tree because the syllables depend on it far more than on the genre:
Cantonese opera and Cantopop share one syllable system and differ in pitch. One open point: a
language can be split by a lower node too (Kurdish is written in at least two quite different
varieties: Kurmanji in Latin script, Sorani in an Arabic-based script), so a subtype may also
override the language.

### How the three traditions differ

This section says what I am confident of and what needs confirming. The HAI-Res wiki has **no
page on Cantonese or Kurdish music** (searches for "Cantonese", "Kurdish", "gongche" return
nothing relevant, 2026-11-11). The nearest pages are listed under each heading; all are
`status: machine` (agent-written, not checked by a person).

#### Pitch systems

- **Hindustani (what the app does now).** A raga is a set of up to twelve pitch classes over a
  tonic, Sa: seven degrees (sa re ga ma pa dha ni), five of which can appear in a lowered and/or
  raised form. Sa and Pa have one form. The app stores a ratio per form (`Raga.tuning`), so it
  already allows non-equal-tempered tuning per swara, in cents. The raga's movement rules
  (which phrases, which notes are emphasised) are not modelled; only the set is.
  Wiki: [Myers & Neuman 2025, IDTAP paper](https://musicai.csail.mit.edu/bib/myers2025-beyond)
  (per-swara tuning in cents); [Tuning systems](https://musicai.csail.mit.edu/concepts/tuning-systems)
  (reports Serrà et al. 2011: Hindustani singing correlates more with equal temperament than with
  just intonation, attributed to the harmonium).
- **Cantonese.** "Cantonese" names a language, and several musics are sung in it. They differ in
  their pitch systems:
  - **Cantonese opera (yueju)** and related narrative song are notated in **gongche** (工尺譜)
    characters (合 士 乙 上 尺 工 凡 六 五…), which name scale degrees relative to a movable
    tonic, much as sargam does. The core is pentatonic with two extra degrees (乙 and 凡/反). I
    understand that the **yifan** (乙反) mode makes those two degrees prominent and that they
    are often sung at pitches between the equal-tempered semitones. *To confirm with someone who
    knows the repertoire: which modes the lab cares about, and how far their intonation departs
    from 12-TET.*
  - **Cantopop** uses Western equal temperament and harmony. If this is the target, the pitch
    set is just a Western scale and the interesting part is the lyrics (below).
- **Kurdish.** Kurdish music shares the modal (maqam) family of the neighbouring Turkish,
  Arabic and Persian traditions, and modes are often named with those words (e.g. Hicaz, Kurd,
  Hüseyni/Bayati, Rast, Saba). Some modes use **neutral intervals** (around three-quarters of a
  tone), and the exact size depends on the region, the instrument (the frets of a tembûr or
  bağlama) and the theory one follows. A mode is more than its note set: it has a tonic, a
  secondary centre and a characteristic melodic path. *To confirm: which region and repertoire,
  and whether the lab wants a fixed theoretical tuning (e.g. Turkish 53-comma or Arabic
  24-quarter-tone) or tunings measured per recording.*
  Wiki: [Makam](https://musicai.csail.mit.edu/concepts/makam) (Turkish makam only; notes that
  only 33 of the 72 theoretical Arel-Ezgi pitches occur in the SymbTr corpus);
  [Şentürk & Chordia 2011](https://musicai.csail.mit.edu/bib/sentrk2011-modeling) (Turkish folk
  uzun hava, quarter tones stored on the bağlama's 17-tone octave plus cent deviations);
  [Microtonality](https://musicai.csail.mit.edu/concepts/microtonality).

What this means for the app: in all three, a single piece uses a small pitch set (5 to about 10
pitch classes per octave) over a movable tonic, and two of the three need tunings off the
12-TET grid. A representation of "named pitch classes with a tuning in cents above the tonic"
covers all of them. A fixed 17-, 24- or 53-step gamut is not needed per piece; it is a property
of the tradition's menu of choices.

#### Sung syllables

- **Hindustani (now).** Each trajectory has an optional start consonant, vowel and end
  consonant, from fixed tables of 33 consonants and 11 vowels in ISO-15919, with Devanagari, IPA
  and English spellings (`Trajectory.cIsos`, `vIsos`, …). The synth's Klatt voice has formants
  for those 11 vowels only (`Sources/IDTAPDSP/src/vowels.cpp`, 15 formant rows mapped to 11
  vowels).
- **Cantonese.** Cantonese is a tone language: each syllable has a lexical tone (six contrastive
  tones; nine if the short "checked" tones on syllables ending in -p, -t, -k are counted
  separately). A syllable is an optional initial consonant, a final (vowel plus an optional
  glide or coda: -m, -n, -ng, -p, -t, -k) and a tone. Romanisations: Jyutping (the LSHK
  standard) and Yale. Writing is in Chinese characters. Song melodies in Cantonese are widely
  reported to follow the tones closely (the melody's movement between syllables tracks the tone
  levels); this matters for analysis, so the tone should be stored, not just the vowel.
  Wiki, nearest: [Zhang, Caro Repetto & Serra 2014](https://musicai.csail.mit.edu/bib/zhang2014-study)
  and [2015](https://musicai.csail.mit.edu/bib/zhang2015-predicting), on tone and melody in
  **Beijing** opera (Mandarin dialects, not Cantonese): the tone shows more in the pitch relation
  between neighbouring syllables than in each syllable's contour shape.
- **Kurdish.** Kurmanji (Hawar Latin alphabet) has eight vowel letters: a, e, ê, i, î, o, u, û.
  Sorani's vowel inventory is similar but written in Arabic-based script. Neither is a tone
  language. *To confirm: the exact vowel inventory and IPA values per variety, and which variety
  the lab's recordings are in.*

What this means for the app: today's model is "consonant + vowel + consonant per trajectory",
with spellings from one table. Other languages need (a) their own tables, with IPA as the
common key, (b) a syllable that spans several trajectories (a Cantonese syllable often carries
a melisma), and (c) for Cantonese, a tone and the character. The current end-consonant field
can hold a coda, but there is nowhere for a tone or a character.

#### Section forms

- **Hindustani (now).** Two fixed label trees: per section (`Piece.initSecCategorization`:
  Alap, Composition Type, Comp.-section/Tempo, Tala, …) and per phrase
  (`Phrase.initPhraseCategorization`: Mohra, Asthai, Antara, Tan, Bol Alap, …). Metres come
  from tala presets (`Meter.talaPresets`: Tintal, Ektal, Jhoomra…).
- **Cantonese opera.** Arias are built from named tune-types and metrical patterns (the
  bangzi/erhuang "banghuang" system, plus fixed tunes and narrative-song types). *I am not
  confident of the right vocabulary; it should come from someone who knows the repertoire.*
  Cantopop would use verse/chorus/bridge.
- **Kurdish.** I don't know a standard section vocabulary. Dengbêj narrative singing is
  commonly described as unmetred and recitative-like, and strophic songs as metred with
  refrains, but the labels should come from the lab.

What this means for the app: section and phrase labels must be per-tradition data, and the
labels must be open-ended (users already have "ad hoc" labels).

## 2. What a music system defines, and where

### Contents

| Part | Contents | Hindustani today |
|---|---|---|
| **Pitch-set family** | the degrees and their names (with spellings in the tradition's script); for each degree the allowed forms and a default tuning in cents; the catalogue of named sets (ragas, modes, scales) | sargam, 7 degrees × lowered/raised, ragas from swara.studio `/getRaagRule` |
| **Pitch labels** | how a pitch is shown on the plot and in menus: "sa", "工", "1", "C", "Do", with an octave mark | sargam letters |
| **Syllable inventory** | per language: consonants, vowels, codas, tones; each with IPA, the native spelling and a romanisation; which synth vowel it sounds as | ISO-15919 tables in `Trajectory` |
| **Section labels** | the per-section and per-phrase label trees | `initSecCategorization`, `initPhraseCategorization` |
| **Metre presets** | named cycles and their groupings | `Meter.talaPresets` |
| **Instruments** | which instruments the New Transcription sheet offers first | the `Instrument` enum (all Hindustani instruments plus violin, harmonium) |
| **Recording metadata** | which fields describe a recording ("raga", "gharana") | swara.studio recording form |

The pitch-set family is the important design choice. Recommendation: a **degree-and-form**
model, which generalises the current one without breaking it:

- A tradition lists its degrees (Hindustani: 7; gongche: 7 or more; maqam: 7) and, for each,
  which forms exist (Hindustani: natural/lowered/raised; Kurdish: e.g. flat, half-flat, natural;
  each form with a default cents value).
- A named set (raga, mode, scale) picks at most two forms per degree, and may override the cents.
- A piece stores the chosen set and its exact cents, as it does today.

This keeps one rule from the current format: at most two forms per degree in a single piece.
That limit is what lets every piece be written into the existing `raga` object (section 3). I
think it holds for nearly all single modes in these traditions, but a maqam passage that uses
both a natural and a half-flat **and** a flat form of the same degree would break it. *Ask: has
anyone seen this in the lab's material?* If it happens, the extra form can still be written as
a pitch with a `logOffset` (the model's output already works this way); it just has no name.

### Built in, or data files?

Recommendation: **data files in the repo, one JSON per top-level system**
(`Resources/MusicSystems/hindustani.json`, `cantonese.json`, `kurdish.json`), each holding its
subtypes as child nodes that list only what they override, plus one JSON per language for
syllables. The plain Western root is built into the app. Reasons:

- Musicologists in the lab can review and correct a JSON file without reading Swift.
- The same files can be shared with the web app later (it could read them from swara.studio, or
  Jon can copy them), so both apps label pitches the same way.
- Adding a fourth tradition is then a data change plus review, not a code change.

Ragas stay where they are, on swara.studio (`/getRaagRule`). Cantonese and Kurdish mode
catalogues start as part of their data file in the app. Moving them to the server too is a
question for Jon.

User-defined sets (a user types the cents for a mode heard on one recording) are stored in the
piece only, as the per-piece tuning already is; they need no data file.

Hindustani's data file is **generated from the existing Swift tables** by a test, and the test
fails if they diverge. The current code paths stay the source of truth for Hindustani until the
web reads the files too.

## 3. How a music system is saved in a transcription

### The new field

One new top-level field on the piece:

```json
"musicSystem": {
  "version": 1,
  "path": ["kurdish", "kurmanji", "dengbej"],
  "language": "kmr",
  "pitchSet": {
    "name": "Hicaz",
    "tonicDegree": 0,
    "degrees": [
      {"degree": 0, "form": "natural",   "cents": 0,   "label": "…"},
      {"degree": 1, "form": "flat",      "cents": 110, "label": "…"},
      {"degree": 2, "form": "natural",   "cents": 386, "label": "…"}
    ]
  }
}
```

- `path`: the node in the tree, top level first (`["cantonese"]`, `["cantonese", "opera"]`).
  Identifiers come from the data files. A path the app doesn't know (a newer data file) falls
  back to its longest known prefix, so a piece never fails to open.
- `language`: an ISO 639-3 code (`hin`, `urd`, `yue`, `kmr` Kurmanji, `ckb` Sorani). Stored
  even though the path implies it, so other tools can read it without the data files.
- `pitchSet`: the named set with each pitch's cents and its label in the system. For a
  Hindustani piece this is omitted: the `raga` object already says everything.
- Section and phrase labels keep using `sectionCatGrid` and the phrase categorisation; the
  system only decides which label tree a new piece starts with.

### The `raga` object stays, and stays correct

The web reads `raga` to draw pitch lines, snap pitches and play the drone. So every piece,
whatever its tradition, still writes a valid `raga`:

- `fundamental` = the tonic.
- Each pitch of the set goes into one swara slot (degree → swara, the lower of two forms →
  `lowered`, the higher → `raised`), with its exact ratio in `ratios` and `tuning`. This is
  lossless for the pitch values: the web already plays and draws non-12-TET ratios.
- `name` = the set's name, e.g. "Hicaz (Kurdish)". **Jon** must confirm how the web treats a
  raga name it does not have rules for (see the open questions); the safest is to always store
  `ruleSet` in the piece, so the web never needs to fetch rules by name.

What the web shows for such a piece today: correct pitch lines at the correct heights, labelled
with sargam. That is wrong but harmless, and fixing it is the one web change the format asks
for (read `musicSystem.pitchSet[].label`).

### Old files and the default

- **No `musicSystem` field → no system: plain Western** (Raymond, 2026-11-13). Pitches are
  labelled with 12-TET note names (C, C♯ … relative to the tonic, or as cents off the nearest
  note when they are off the grid), and there are no syllable tables or tradition labels.
- A plain piece still writes a `raga` object, because the web needs one: a 12-note chromatic
  set over the tonic, with a neutral name. *Jon: which name, and is a 12-note "raga" fine?*
- The Swift app writes `musicSystem` for every new piece that has a system, including
  Hindustani ones (`{"version": 1, "path": ["hindustani"], "language": "hin"}`).

**Existing files.** Every transcription on swara.studio today is Hindustani in practice (it has
a raga, sargam labels, Hindustani section labels) and has no field. Under the new default they
would all turn plain Western the moment the app reads the default. Options:

1. **Recommended: stamp them once.** A one-time server migration (Jon) writes
   `"musicSystem": {"version": 1, "path": ["hindustani"], "language": "hin"}` into every existing
   transcription; the Swift app does the same to files under "On this Mac" on first launch of
   the new version (they are local copies of the same kind of piece). After that, "no field"
   only ever means plain. The app's switch to Western labels for plain pieces ships after the
   migration, not before.
2. Infer it in the loaders: no field **and** a raga with a rule set → Hindustani. No migration,
   but the rule then lives in both apps forever, and a plain piece can never have a raga.
3. Accept the change: old pieces show Western note names until someone picks Hindustani on them.

*Raymond: is option 1 what you meant, or did you mean 3?*

### Round trip through the web

The Swift app keeps unknown keys on every model object (`extra`), so it never loses a field the
web adds. The web must do the same for `musicSystem`, or a piece edited on swara.studio would
come back with no system, that is, as plain Western.

What I could check (2026-11-11). The web repo (`idtap-platform`) is not on this Mac, so these
come from Jon's Python client `idtap` 0.1.58, which ports the web's model, and from the Swift
port's notes on the server. **The two web facts that matter are unverified.**

- **Python client: drops unknown keys.** `Piece.from_json` deletes keys outside
  `_ALLOWED_JSON_KEYS` with a warning, and `to_json` writes only known fields
  (`idtap/classes/piece.py:106-116`, `:1683-1697`, `:1566-1605`). A piece loaded and re-saved
  through Python (e.g. by a lab script) loses `musicSystem` from what it sends.
- **Server: probably keeps what it isn't sent.** A comment in the Python client says
  `updateTranscription` uses Mongo `$set` (`piece.py:1599-1601`). If so, a client that omits
  `musicSystem` leaves the stored value alone, and the field survives web and Python saves. If
  the handler replaces the whole document instead, it is lost on the first web save.
- **Web client: unknown.** Whether `src/ts/model/piece.ts` keeps unknown keys needs checking in
  that repo. The Python port mirrors it and drops them, so assume the web drops them too.
- **No format version** exists in the piece JSON today; migrations happen silently in the
  loaders. `musicSystem.version` is local to the new field.
- **Library list.** `/getAllTranscriptions` returns a fixed projection (`raga.name`,
  `instrumentation`, `soloist`, …; `docs/briefs/api.md:52-56`), so the tradition will not show in
  library lists, or be searchable, until that projection includes it.
- **The `raga` object** is limited to sargam slots in both clients: seven swaras, lowered/raised
  on five, at most twelve ratios, tuning keyed by swara name (`idtap/classes/raga.py:21-51`,
  `:200`, `:240-280`). The slot mapping above stays inside those limits, which is why it was
  chosen.

Until Jon confirms, the safe behaviour is: the field is written by the Swift app, treated as
optional everywhere, and if it is missing the piece is shown as plain Western, even if it
isn't. The cost of losing it is only the label (and the pitch names), because the pitches
themselves are in `raga`.

### What Jon must agree to

1. The name and shape of the top-level `musicSystem` field (a `path` in the system tree), and
   the identifiers (`hindustani`, `cantonese`, `kurdish` and their subtypes; ISO 639-3 language
   codes).
2. "Missing means no system, plain Western" as the rule in both apps, and the one-time
   migration that stamps every existing transcription `hindustani` first. Plus the `raga`
   object a plain piece writes (a 12-note chromatic set; its name).
3. The server keeping `musicSystem` on save (check that `updateTranscription` uses `$set` and
   filters no keys), the web's `Piece` keeping it on load and save, and the Python client adding
   it to `_ALLOWED_JSON_KEYS`.
4. Non-Hindustani pitch sets written into `raga` by slot, with a raga `name` that has no
   `/getRaagRule` entry and a stored `ruleSet`. Check what the web does with such a name (does
   it try to fetch rules, list it in raga menus, or fail?).
5. Reading pitch labels from `musicSystem.pitchSet` in the web plot, so Kurdish and Cantonese
   pieces stop showing sargam. (This is the one change the web needs for the pieces to look
   right; everything else is optional.)
6. Later, if wanted: the syllable additions (tone, character, multi-trajectory syllable), the
   data files shared with the web, mode catalogues on the server like ragas, and the tradition
   in the library list and recording metadata.

## 4. What changes in the app

### Core model (`Sources/IDTAPCore`)

- `MusicSystem` value type (path, language, pitch set), with `fromJSON`/`toJSON`;
  `Piece.musicSystem`, `nil` meaning plain Western.
- A `MusicSystemCatalogue` that loads the data files and resolves a path by inheritance (each
  node's settings over its parent's, over the plain Western root).
- Pitch labels go through the music system instead of `Pitch.sargamNames` / `Raga.sargamLetters`
  (`DisplayDescription.sargamLines`, `ScoreBuilder.tuningTones`, the pitch menus). For
  Hindustani it returns exactly today's strings.
- Writing a non-Hindustani pitch set into the `raga` object (the slot mapping above), and the
  reverse when reading.
- Syllables: per-language tables replace the fixed `cIsos`/`vIsos` arrays behind
  `updateVowel`/`addConsonant`. Trajectory fields keep their names (`vowel`, `vowelIpa`, …) so
  the format does not change; `vowelHindi` stays Devanagari-only and is left empty for other
  scripts. New, optional: a per-trajectory `tone` and a syllable `text` (character), and a way to
  mark that several trajectories form one syllable. *These are format additions; they need Jon.*
- The synth's vowel table maps by IPA to the nearest of its 15 formant rows. Vowels with no
  close row (for example Cantonese front rounded [y], [œ]) need new rows; until then they
  sound as the nearest vowel.
- Analysis (`Query`, pitch prevalence) compares pitches by swara/raised. For other traditions
  that still works on the slot mapping, but its labels must go through the music system.

### Editor (app · UI/UX owns these views; changes go through that session)

- New Transcription sheet: a **Music system** menu above "Raga" (None, Hindustani ▸ …,
  Cantonese ▸ Opera / Cantopop, Kurdish ▸ …). The "Raga" field then reads "Raga", "Mode" or
  "Scale" and lists that node's sets, or disappears for None.
- A small piece-settings panel to change the system and pitch set of an existing piece, with
  the cents of each pitch editable (the web has per-swara tuning; the app needs it here anyway).
- Vowel/consonant menus, the section and phrase label menus, and the metre presets read from
  the music system.
- The plot's pitch lines and the "Sargam Magnet" snap to the piece's pitch set (they already
  follow `raga.ratios`, so this is mostly labels).

### Transcribe (app · model integration owns this path)

What the model does today:
- It finds Sa from the recording (`estimate_sa`), then emits pitches as Sa plus an offset in
  ⅓-semitone steps (`renderer._pitch`: `swara: 'sa', log_offset: steps / 36`). The output is
  **not snapped to the raga**; the raga name only labels the piece. So the format side works for
  any tradition.
- The model was trained on Hindustani vocals (and synthetic voices rendered from Hindustani-like
  token sequences), always with the vowel "a".

What that means for Cantonese and Kurdish:
- **Accuracy is unknown.** Pitch tracking may transfer reasonably (it is mostly acoustics), but
  the model's grammar has learned Hindustani melodic shapes, ornaments and phrase lengths, and it
  may pull other melodies toward them. Measure before claiming anything: a handful of
  hand-annotated clips per tradition, scored the same way as `real_v1`.
- **⅓-semitone steps (33 cents)** cannot hit a 150-cent neutral second exactly (it lands at 133
  or 167). For Kurdish, a post-step that snaps to the piece's pitch set, or a finer pitch
  vocabulary in a later model, would be needed. The error is within what the model already
  misses on pitch, so it is not the first problem.
- **Sa / tonic.** `estimate_sa` assumes a drone-like tonic in the 100–200 Hz octave (and has a
  known octave bug, STATE §10). Cantopop has no drone and its "tonic" can change between
  sections; Kurdish solo singing usually has a clear final but no drone. The user should type
  the tonic for these traditions until estimation is checked.
- **Syllables.** The model emits no vowels; the helper writes "a". Nothing changes here.
- **The helper builds the piece with the Python `idtap` client** (`build_piece` in
  `sing_to_idtap.py`), which rejects unknown keys. So the app, not the helper, adds
  `musicSystem` (and maps the pitch set into `raga`) after it reads the helper's JSON.
- Recommendation: allow Transcribe for any tradition, with a note in the sheet ("the model was
  trained on Hindustani singing; check the result"), and record the tradition in
  `provenance.json`, so the training pairs (goal 3) are labelled and a later model can be
  fine-tuned per tradition.

## 5. Plan

Small PRs, each from main on an issue branch. Existing pieces must look the same at every step,
so the plain-Western display waits for the migration (step 2).

1. **Field.** `MusicSystem` type, `Piece.musicSystem` (absent → `nil`), round-trip tests
   including an old fixture, an unknown path and an unknown `musicSystem` version. No UI and no
   display change yet. (Needs Jon's OK on the field name and shape first.)
2. **Stamp existing pieces `hindustani`.** The app stamps local files on first launch; Jon runs
   the server migration. Only after both does a missing field show as plain Western.
3. **Hindustani data file.** `hindustani.json` generated from today's tables, the catalogue
   loader, and a test that the two agree. Pitch labels, section trees and syllable tables go
   through the catalogue; output is byte-identical for every fixture.
4. **Plain Western and pitch sets beyond ragas.** Western note-name labels for pieces with no
   system; the degree-and-form model, writing a set into `raga` and back, tests on a 150-cent
   neutral interval and a 5-note set. Still no UI.
5. **Music-system menu in the New Transcription sheet and piece settings** (with app · UI/UX), plus the
   per-pitch cents editor.
6. **Cantonese and Kurdish data files** (with their subtypes), once the lab has said which repertoire and supplied or
   checked the pitch sets, vowels and labels. Synth vowel mapping by IPA.
7. **Syllable extras** (tone, character, multi-trajectory syllable), only after Jon agrees to the
   format.
8. **Transcribe**: music system in provenance, the "trained on Hindustani" note, typed tonic for
   non-Hindustani pieces; then a small accuracy check on hand-annotated non-Hindustani clips
   (with the model sessions).

## Open questions

For Raymond (and the lab):

1. **Which Cantonese music?** Cantonese opera (gongche, yifan mode), Cantopop (12-TET; the
   interest is tone and melody), or both? Which **Kurdish** music: which region, variety
   (Kurmanji or Sorani) and genres (dengbêj, songs with tembûr, …)?
2. Is there a person in or near the lab who can supply or check the pitch sets, vowel lists and
   section labels for each? I have kept musicology claims general and marked them; the data
   files should not ship without that check.
3. For Kurdish tuning: fixed theoretical values (which theory?), or tunings measured per
   recording, with the mode only naming the degrees?
4. Is the first-guess tree in section 1 right: which subtypes under each system, and is
   Kurmanji/Sorani a subtype of Kurdish or a language setting on any Kurdish node?
5. Existing pieces under the new "no field = plain Western" default: stamp them all Hindustani
   once (recommended), infer it, or let them show as Western (section 3)?
6. Is Transcribe on non-Hindustani recordings wanted now (with the warning), or hidden until
   it has been measured?
7. Are there recordings already on swara.studio in these traditions, and how are they labelled
   (their "raga" field)?

For Jon (through Raymond):

1. Does `updateTranscription` `$set` the posted fields, or replace the document? Does
   `piece.ts` keep unknown top-level keys?
2. Is `musicSystem` (with a `path` in the tree) an acceptable name and shape? Can he run a
   one-time migration that stamps every existing transcription `hindustani`, so that "absent"
   can mean plain Western? What `raga` should a plain piece carry?
3. What does the web do with a raga name that has no rules in the database but a stored
   `ruleSet`?
4. Would he rather mode catalogues live on swara.studio (like ragas) from the start, or in the
   apps' data files first?
5. Is he interested in the web reading the same per-tradition data files?

Also to check by someone with the web repo: the steps in section 3 that are marked unverified.
That repo is not on this Mac; `docs/distribution-plan.md:200` says the same.
