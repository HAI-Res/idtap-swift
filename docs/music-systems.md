# Music systems: labelling a transcription with its tradition

Status: design note, 2026-11-11, session "app · music systems". No code yet. Waiting for
Raymond's review; the parts marked **Jon** need his agreement because the file format is shared
with swara.studio.

## Summary

- A transcription gets a **music system**: a tradition (Hindustani, Cantonese, Kurdish), an
  optional genre within it, and the language that is sung. The tradition picks the defaults for
  four things: the **pitch set** (the notes and their tuning in cents), the **syllable
  inventory**, the **section and phrase labels**, and the **metre presets**.
- The pitch set of a single piece is still written as the existing `raga` object, so the web can
  open and play every file. The current format already stores any ratio per note, so a Kurdish
  mode with a neutral third, or a Cantonese yifan scale, fits as long as the mode has at most
  twelve notes per octave and at most two on each of seven degrees. Only the labels ("sa",
  "re♭") are wrong for other traditions, and the new field carries the right ones.
- The new information goes in one new top-level field, `musicSystem`. A file without it is
  Hindustani, so every existing file keeps its meaning.
- The definitions (pitch sets, syllables, section labels) live in **data files** in the repo,
  one per tradition, read by the app at start-up. Hindustani's is generated from today's tables,
  so nothing about it changes.
- Transcribe: the model was trained on Hindustani vocals only. Its pitch output is not tied to a
  raga (Sa plus an offset in ⅓-semitone steps), so it can run on other traditions, but its
  accuracy there is unmeasured, and the Sa estimate and the vowel are Hindustani assumptions. The
  app should allow it with a clear "trained on Hindustani singing" note, and keep those runs as
  labelled training pairs.
- First PRs are small and change no behaviour for Hindustani pieces: the field and its default,
  then the Hindustani data file, then labels, then the two new traditions.

Before anything is built, Raymond (and whoever in the lab knows these repertoires) needs to say
**which** Cantonese and Kurdish music is meant. See "Open questions".

## 1. What "style" means here

### Tradition, genre and language are three different things

The brief asks whether "style" is a tradition or a genre. The app needs both, and a third axis:

| Axis | What it decides | Hindustani | Cantonese | Kurdish |
|---|---|---|---|---|
| **Tradition** | pitch-set family and its labels, section vocabulary, metre presets | Hindustani | Cantonese opera, or Cantopop, or another (to confirm) | Kurdish (regional practices differ, see below) |
| **Genre** (optional) | finer defaults: which section labels show first, which pitch sets are offered | khyal, dhrupad, thumri, ghazal… (today these are section labels under "Composition Type") | e.g. opera aria vs. song | e.g. dengbêj narrative song vs. strophic song (to confirm) |
| **Language** | the syllable inventory and how syllables are written | Hindi/Urdu (also Braj, Punjabi…) | Cantonese (Yue) | Kurmanji, Sorani (also Zazaki, Gorani) |

Language is separate because the sung syllables depend on the language, not on the musical
tradition: a Hindustani bandish can be in Braj or Punjabi, and Kurdish singing is in at least two
quite different written varieties (Kurmanji, written in Latin script; Sorani, written in an
Arabic-based script). Tying syllables to the tradition would force a second "Kurdish" for each
variety.

Recommendation: store all three, but let the tradition fill in the other two with defaults, so
the user normally picks one thing.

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

Recommendation: **data files in the repo, one JSON per tradition**
(`Resources/MusicSystems/hindustani.json`, `cantonese.json`, `kurdish.json`), plus one JSON per
language for syllables. Reasons:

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
  "tradition": "kurdish",
  "genre": "dengbej",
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

- `tradition`, `genre`: identifiers from the data files (`"hindustani"`, `"cantonese"`,
  `"kurdish"`).
- `language`: an ISO 639-3 code (`hin`, `urd`, `yue`, `kmr` Kurmanji, `ckb` Sorani).
- `pitchSet`: the named set with each pitch's cents and its label in the tradition. For a
  Hindustani piece this is omitted: the `raga` object already says everything.
- Section and phrase labels keep using `sectionCatGrid` and the phrase categorisation; the
  tradition only decides which tree a new piece starts with.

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

- No `musicSystem` field → Hindustani. Nothing is rewritten on open.
- The Swift app writes `musicSystem` for every **new** piece, including Hindustani ones
  (`{"version": 1, "tradition": "hindustani", "language": "hin"}`), so the label is explicit
  from now on. Opening and re-saving an old file does not add it unless the user changes the
  system.

### Round trip through the web

The Swift app keeps unknown keys on every model object (`extra`), so it never loses a field the
web adds. The web must do the same for `musicSystem`, or a piece edited on swara.studio would
come back as Hindustani.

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
optional everywhere, and if it is missing the piece is shown as Hindustani, even if it isn't.
The cost of losing it is only the label (and the pitch names), because the pitches themselves
are in `raga`.

### What Jon must agree to

1. The name and shape of the top-level `musicSystem` field, and the identifiers
   (`hindustani`, `cantonese`, `kurdish`; ISO 639-3 language codes).
2. "Missing means Hindustani" as the rule in both apps.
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

- `MusicSystem` value type (tradition, genre, language, pitch set), with `fromJSON`/`toJSON`;
  `Piece.musicSystem`, defaulting to Hindustani when absent.
- A `MusicSystemCatalogue` that loads the data files.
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

- New Transcription sheet: a **Tradition** menu above "Raga", which then reads "Raga", "Mode"
  or "Scale" and lists that tradition's sets; Language under it, defaulted.
- A small piece-settings panel to change the tradition and pitch set of an existing piece, with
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

Small PRs, each from main on an issue branch, each changing nothing for Hindustani pieces until
step 6.

1. **Field and default.** `MusicSystem` type, `Piece.musicSystem` (absent → Hindustani),
   round-trip tests including an old fixture and a file with an unknown `musicSystem` version.
   No UI. (Needs Jon's OK on the field name and shape first.)
2. **Hindustani data file.** `hindustani.json` generated from today's tables, the catalogue
   loader, and a test that the two agree. Pitch labels, section trees and syllable tables go
   through the catalogue; output is byte-identical for every fixture.
3. **Pitch sets beyond ragas.** The degree-and-form model, writing a set into `raga` and back,
   tests on a 150-cent neutral interval and a 5-note set. Still no UI.
4. **Tradition in the New Transcription sheet and piece settings** (with app · UI/UX), plus the
   per-pitch cents editor.
5. **Cantonese and Kurdish data files**, once the lab has said which repertoire and supplied or
   checked the pitch sets, vowels and labels. Synth vowel mapping by IPA.
6. **Syllable extras** (tone, character, multi-trajectory syllable), only after Jon agrees to the
   format.
7. **Transcribe**: tradition in provenance, the "trained on Hindustani" note, typed tonic for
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
4. Is "tradition + optional genre + language" the right shape, or does Raymond want genre to
   carry more (e.g. its own section labels)?
5. Is Transcribe on non-Hindustani recordings wanted now (with the warning), or hidden until
   it has been measured?
6. Are there recordings already on swara.studio in these traditions, and how are they labelled
   (their "raga" field)?

For Jon (through Raymond):

1. Does `updateTranscription` `$set` the posted fields, or replace the document? Does
   `piece.ts` keep unknown top-level keys?
2. Is `musicSystem` an acceptable name and shape, and is "absent means Hindustani" right?
3. What does the web do with a raga name that has no rules in the database but a stored
   `ruleSet`?
4. Would he rather mode catalogues live on swara.studio (like ragas) from the start, or in the
   apps' data files first?
5. Is he interested in the web reading the same per-tradition data files?

Also to check by someone with the web repo: the steps in section 3 that are marked unverified.
That repo is not on this Mac; `docs/distribution-plan.md:200` says the same.
