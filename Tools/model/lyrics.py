"""The words of a sung recording as timed syllables: a speech recogniser that knows the language hears the text
(Whisper large-v3), a forced aligner places each character in the audio (MMS, CTC), and the characters become
syllables of the piece's phoneme pack. The student finds where notes and syllables start; it cannot know words
(its own text output is a per-frame guess). So the syllable tier is rebuilt from the aligned text: each syllable
goes on the nearest trajectory start.

    piece_json, report = add_lyrics(piece_json, "voice_stem.wav", "hin")

Languages: hin (Devanagari), yue-jyutping (characters -> Jyutping, needs pycantonese), kmr-script_latin (Kurmanji).
Whisper has no Kurmanji, so for it MMS both hears and places the text: its own reading, each word that is not in
the Kurmanji word list (data/kmr_lexicon.tsv) replaced by a listed word within two letter edits when that costs
little against the audio (the November dengbêj word check), and dengbêj vocables ("wey", "lê", "hey") kept as
heard. Anything else returns the piece unchanged with report["lyrics"] = "unsupported". Needs transformers; the two models are about
7 GB on first use. Runs on CUDA, else Apple MPS, else the CPU.
"""
from __future__ import annotations

import bisect
import re
import unicodedata

import numpy as np

try:
    from . import syllables as SY
except ImportError:                                           # the app's flat copy (Tools/model)
    import syllables as SY

LANGS = {"hin": {"whisper": "hi", "mms": "hin"},
         "yue-jyutping": {"whisper": "yue", "mms": "yue-script_traditional"},
         "kmr-script_latin": {"mms": "kmr-script_latin", "lexicon": "kmr_lexicon.tsv"}}
WHISPER, ALIGNER = "openai/whisper-large-v3", "facebook/mms-1b-all"
SR, LO, HI = 16000, 12.0, 20.0                                # the recogniser hears 12-20 s at a time, cut at quiet points


def _device():
    import torch
    if torch.cuda.is_available():
        return "cuda"
    if getattr(torch.backends, "mps", None) is not None and torch.backends.mps.is_available():
        return "mps"
    return "cpu"


def _load(stem):
    from math import gcd
    import soundfile as sf, torch
    from scipy.signal import resample_poly
    wav, sr = sf.read(stem, dtype="float32", always_2d=True)
    x, g = wav.mean(1), gcd(int(sr), SR)
    if sr != SR:
        x = resample_poly(x, SR // g, int(sr) // g).astype(np.float32)
    return torch.from_numpy(np.ascontiguousarray(x))


def forced_align(lp, tokens, blank):
    """CTC forced alignment (Viterbi): log-probabilities [frames, classes] and the token ids to place ->
    (the first frame of each token, its probability there). Blanks may sit between any two tokens and must sit
    between two equal ones."""
    T, n = lp.shape[0], len(tokens)
    ext = [blank] * (2 * n + 1)
    ext[1::2] = tokens
    S = len(ext)
    NEG = -1e30
    dp = np.full((T, S), NEG); bp = np.zeros((T, S), np.int8)
    dp[0, 0] = lp[0, blank]; dp[0, 1] = lp[0, ext[1]]
    idx = np.array(ext)
    skip = np.zeros(S, bool)
    skip[2:] = (idx[2:] != blank) & (idx[2:] != idx[:-2])
    for t in range(1, T):
        stay = dp[t - 1]
        prev = np.concatenate(([NEG], dp[t - 1, :-1]))
        prev2 = np.where(skip, np.concatenate(([NEG, NEG], dp[t - 1, :-2])), NEG)
        cand = np.stack([stay, prev, prev2])
        bp[t] = cand.argmax(0)
        dp[t] = cand.max(0) + lp[t, idx]
    s_ = S - 1 if dp[T - 1, S - 1] >= dp[T - 1, S - 2] else S - 2
    first = [None] * n
    for t in range(T - 1, -1, -1):
        if s_ % 2 == 1:
            first[(s_ - 1) // 2] = t                    # overwritten going back: ends as the token's first frame
        s_ -= int(bp[t, s_])
    return [(f if f is not None else 0, float(np.exp(lp[f if f is not None else 0, k]))) for f, k in zip(first, tokens)]


_MMS = {}


def _mms(lang):
    """(processor, model on the device) for an MMS adapter, kept: hearing and placing use the same one."""
    if lang not in _MMS:
        from transformers import AutoProcessor, Wav2Vec2ForCTC
        proc = AutoProcessor.from_pretrained(ALIGNER, target_lang=lang)
        model = Wav2Vec2ForCTC.from_pretrained(ALIGNER, target_lang=lang, ignore_mismatched_sizes=True).eval().to(_device())
        _MMS.clear()
        _MMS[lang] = (proc, model)
    return _MMS[lang]


def _spans(wav):
    """12-20 s stretches cut at quiet points, the silent ones left out."""
    hop = SR // 50
    rms = wav[: len(wav) // hop * hop].reshape(-1, hop).pow(2).mean(1).sqrt().numpy()
    cuts, p = [0], 0
    while (len(wav) - p) / SR > HI:
        f0, f1 = int((p / SR + LO) * 50), int((p / SR + HI) * 50)
        p = (f0 + int(np.argmin(rms[f0:f1]))) * hop
        cuts.append(p)
    cuts.append(len(wav))
    loud = float(np.percentile(rms, 95)) + 1e-9 if len(rms) else 1.0
    return [(s0, s1) for s0, s1 in zip(cuts[:-1], cuts[1:])
            if s1 - s0 >= SR // 2 and float(wav[s0:s1].abs().max()) >= 0.02 * loud]


def recognise(wav, language, progress=lambda *a, **k: None):
    """[{t0, t1, text}]: what the recogniser hears in each 12-20 s stretch that has singing in it."""
    if "whisper" not in LANGS[language]:
        return _recognise_ctc(wav, language, progress)
    import torch
    from transformers import pipeline
    spans = _spans(wav)

    def run(device):
        pipe = pipeline("automatic-speech-recognition", model=WHISPER, device=device,
                        torch_dtype=torch.float16 if device == "cuda" else torch.float32)
        out = []
        for n, (s0, s1) in enumerate(spans):
            res = pipe({"raw": wav[s0:s1].numpy(), "sampling_rate": SR},
                       generate_kwargs={"language": LANGS[language]["whisper"], "task": "transcribe"})
            text = res["text"].strip()
            if text:
                out.append({"t0": s0 / SR, "t1": s1 / SR, "text": text})
            progress("lyrics", n + 1, len(spans))
        del pipe
        return out
    dev = _device()
    try:
        return run(dev)
    except Exception:                                         # noqa: BLE001  (an operation MPS lacks: the CPU has it)
        if dev == "cpu":
            raise
        return run("cpu")


# Dengbêj vocables: sung syllables that are not dictionary words and must not be "repaired" into one
VOCABLE = re.compile(r"^(h?e+y*|ê+y*|w?a+y+ê*y*|(he)?y?w?a+|l[êe]+|o+|y[êe]+y*|h[êe]+|hey+|wey+|ax+|a+h*|e+h+|way[êe]y*|lo+|ey+)$")


class Lexicon:
    """A word list with counts, and every listed word within two letter edits of a string (symmetric deletes)."""

    def __init__(self, path):
        from pathlib import Path
        self.count = {}
        for line in Path(path).read_text(encoding="utf-8").splitlines():
            if line and not line.startswith("#"):
                w, c = line.split("\t")
                self.count[w] = int(c)
        self._del = {}
        for w in self.count:
            for d in self._deletes(w):
                self._del.setdefault(d, []).append(w)

    @staticmethod
    def _deletes(w, depth=2):
        out, layer = {w}, {w}
        for _ in range(depth):
            layer = {x[:i] + x[i + 1:] for x in layer if len(x) > 1 for i in range(len(x))}
            out |= layer
        return out

    def near(self, word, maxd):
        cands = set()
        for d in self._deletes(word, maxd):
            cands.update(self._del.get(d, ()))
        return [(c, d) for c in cands if (d := _edits(word, c)) <= maxd]


def _edits(a, b):
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def path_score(lp, tokens, blank):
    """Log-probability of the best CTC path that spells `tokens` over the frames of `lp` [frames, classes]."""
    T, n = lp.shape[0], len(tokens)
    if n == 0 or T < n:
        return -1e9
    ext = [blank] * (2 * n + 1)
    ext[1::2] = tokens
    idx, S, NEG = np.array(ext), 2 * n + 1, -1e30
    skip = np.zeros(S, bool)
    skip[2:] = (idx[2:] != blank) & (idx[2:] != idx[:-2])
    dp = np.full(S, NEG); dp[0] = lp[0, blank]; dp[1] = lp[0, ext[1]]
    for t in range(1, T):
        prev = np.concatenate(([NEG], dp[:-1]))
        prev2 = np.where(skip, np.concatenate(([NEG, NEG], dp[:-2])), NEG)
        dp = np.maximum(np.maximum(dp, prev), prev2) + lp[t, idx]
    return float(max(dp[-1], dp[-2]))


def repair(word, lp, vocab, blank, lex):
    """(the word to write, what happened): kept if listed or a vocable; else the listed word within two edits that
    best trades sound (nats lost against the raw reading, over the word's own frames) for frequency, if the sound
    allows it. Thresholds from word_check.py (2026-11-16)."""
    import math
    if word in lex.count:
        return word, "word"
    if VOCABLE.match(word):
        return word, "vocable"
    letters = [c for c in word if c in vocab]
    base = path_score(lp, [vocab[c] for c in letters], blank)
    best = None
    for c, _ in lex.near(word, 1 if len(word) <= 3 else 2):
        if any(ch not in vocab for ch in c):
            continue
        cost = base - path_score(lp, [vocab[ch] for ch in c], blank)
        total = cost - 0.6 * math.log(lex.count[c])
        if best is None or total < best[0]:
            best = (total, c, cost)
    if best and best[2] < 4.0 + 1.5 * (len(word) > 5):
        return best[1], "repaired"
    return word, "unknown"


def _recognise_ctc(wav, language, progress):
    """MMS hears the text itself (greedy CTC), then each word is checked against the language's word list."""
    import torch
    from pathlib import Path
    lang = LANGS[language]
    proc, model = _mms(lang["mms"])
    vocab, blank = proc.tokenizer.get_vocab(), proc.tokenizer.pad_token_id
    inv = {v: k for k, v in vocab.items()}
    sep = vocab.get("|")
    lex = Lexicon(Path(__file__).parent / "data" / lang["lexicon"]) if lang.get("lexicon") else None
    spans, out = _spans(wav), []
    for n, (s0, s1) in enumerate(spans):
        x = wav[s0:s1]
        x = x / (x.abs().max() + 1e-9) * 0.9
        inp = proc(x.numpy(), sampling_rate=SR, return_tensors="pt").to(model.device)
        with torch.no_grad():
            lp = model(**inp).logits[0].float().log_softmax(-1).cpu().numpy().astype(np.float64)
        ids, words, cur, prev = lp.argmax(-1), [], [], blank
        for f, k in enumerate(ids):                          # collapse repeats, drop blanks, split at "|"
            if k != prev and k != blank:
                if k == sep:
                    if cur: words.append(cur); cur = []
                else:
                    cur.append((f, inv[int(k)]))
            prev = k
        if cur:
            words.append(cur)
        heard, raw, verdicts = [], [], []
        for wi, w in enumerate(words):
            text = "".join(c for _, c in w)
            raw.append(text)
            if lex is None:
                heard.append(text); continue
            f0 = max(words[wi - 1][-1][0] + 1 if wi else 0, w[0][0] - 12)
            f1 = min(words[wi + 1][0][0] - 1 if wi + 1 < len(words) else len(ids) - 1, w[-1][0] + 12)
            fixed, v = repair(text, lp[f0:f1 + 1], vocab, blank, lex)
            heard.append(fixed); verdicts.append(v)
        if heard:
            out.append({"t0": s0 / SR, "t1": s1 / SR, "text": " ".join(heard), "raw": " ".join(raw), "verdicts": verdicts})
        progress("lyrics", n + 1, len(spans))
    return out


def align(wav, utterances, language):
    """Each utterance's characters with a start time: [{t0, t1, text, chars: [{c, t, p, word_end}]}]."""
    import torch
    proc, model = _mms(LANGS[language]["mms"])
    dev = model.device
    vocab, blank = proc.tokenizer.get_vocab(), proc.tokenizer.pad_token_id
    out = []
    for u in utterances:
        chars, ends = [], []
        for word in u["text"].split():
            cs = [c for c in unicodedata.normalize("NFC", word)]
            chars += cs; ends += [False] * (len(cs) - 1) + [True]
        known = [(i, vocab[c]) for i, c in enumerate(chars) if c in vocab]
        if len(known) < 2:
            continue
        x = wav[int(u["t0"] * SR):int(u["t1"] * SR)]
        x = x / (x.abs().max() + 1e-9) * 0.9
        inp = proc(x.numpy(), sampling_rate=SR, return_tensors="pt").to(dev)
        with torch.no_grad():
            lp = model(**inp).logits.float().log_softmax(-1).cpu()
        if len(known) > lp.shape[1]:
            continue
        frame = (len(x) / SR) / lp.shape[1]
        placed = forced_align(lp[0].numpy().astype(np.float64), [k for _, k in known], blank)
        starts, conf = [f * frame for f, _ in placed], [c for _, c in placed]
        t, p = [None] * len(chars), [0.0] * len(chars)
        for (i, _), s, c in zip(known, starts, conf):
            t[i], p[i] = u["t0"] + s, c
        idx = [i for i in range(len(chars)) if t[i] is not None]
        if not idx:
            continue
        for i in range(len(chars)):                           # a character the aligner has no symbol for: between its neighbours
            if t[i] is None:
                lo = max([k for k in idx if k < i], default=None); hi = min([k for k in idx if k > i], default=None)
                t[i] = (t[hi] - 0.2 * (hi - i) if lo is None else t[lo] + 0.2 * (i - lo) if hi is None
                        else t[lo] + (t[hi] - t[lo]) * (i - lo) / (hi - lo))
        out.append({"t0": u["t0"], "t1": u["t1"], "text": u["text"],
                    "chars": [{"c": c, "t": float(x_), "p": pp, "word_end": e} for c, x_, pp, e in zip(chars, t, p, ends)]})
    return out


_HAN = re.compile(r"[㐀-鿿]")
_DEVA_SIGNS = set("ंँःऺऻ़ॅॉ")


def _hindi(aligned):
    """Aksharas as syllables: a consonant (or an independent vowel) with its vowel sign. A bare consonant that ends
    a word has no vowel of its own in speech (बाबुल is bā-bul, not bā-bu-la): it closes the syllable before it."""
    matra = set(SY.MATRA) | {SY.VIRAMA} | _DEVA_SIGNS
    out = []
    for u in aligned:
        ch, i, word_first = u["chars"], 0, True
        while i < len(ch):
            c = ch[i]["c"]
            if not ("ऀ" <= c <= "ॿ") or c in matra or c in "।॥":
                word_first = word_first or ch[i]["word_end"]; i += 1
                continue
            j = i + 1
            while j < len(ch) and (ch[j]["c"] in matra or ch[j - 1]["c"] == SY.VIRAMA) and not ch[j - 1]["word_end"]:
                j += 1
            text, ends_word = "".join(x["c"] for x in ch[i:j]), ch[j - 1]["word_end"]
            k = SY.keys(text, "hin")
            bare = j == i + 1 and k.get("onset") and k.get("nucleus") == "a"      # a consonant letter alone
            if bare and ends_word and not word_first and out and "coda" not in SY.keys(out[-1]["text"], "hin"):
                out[-1]["text"] += text                       # the closing consonant of the syllable before
            else:
                out.append({"t": ch[i]["t"], "text": text, "roman": ""})
            word_first = ends_word
            i = j
    for s in out:
        s["keys"] = SY.keys(s["text"], "hin")
    return out


_KMR_VOWELS = set("aeêiîouû")


def kurmanji_syllables(word):
    """A Kurmanji word in Latin letters -> its syllables: one per vowel; between two vowels a single consonant
    starts the next syllable and of a run the last does ("dengbêj" -> deng-bêj, "kilam" -> ki-lam). "xw" counts
    as one consonant (xwe, dixwaze -> di-xwa-ze). A word with no vowel is one syllable."""
    w = unicodedata.normalize("NFC", word.lower())
    units, i = [], 0
    while i < len(w):
        n = 2 if w.startswith("xw", i) else 1
        units.append(w[i:i + n]); i += n
    vi = [k for k, u in enumerate(units) if u in _KMR_VOWELS]
    if len(vi) < 2:
        return [w]
    cuts = []
    for a, b in zip(vi[:-1], vi[1:]):
        gap = b - a - 1
        cuts.append(b if gap == 0 else b - 1)
    out, start = [], 0
    for c in cuts:
        out.append("".join(units[start:c])); start = c
    out.append("".join(units[start:]))
    return out


def _kurmanji(aligned):
    out = []
    for u in aligned:
        ch, i = u["chars"], 0
        while i < len(ch):
            j = i
            while not ch[j]["word_end"]:
                j += 1
            word, k = ch[i:j + 1], 0
            for syl in kurmanji_syllables("".join(c["c"] for c in word)):
                out.append({"t": word[min(k, len(word) - 1)]["t"], "text": syl, "roman": "",
                            "keys": SY.keys(syl, "kmr-script_latin")})
                k += len(syl)
            i = j + 1
    return out


def _cantonese(aligned):
    import pycantonese
    out = []
    for u in aligned:
        for c in u["chars"]:
            if not _HAN.match(c["c"]):
                continue
            jp = pycantonese.characters_to_jyutping(c["c"])[0][1] or ""
            out.append({"t": c["t"], "text": c["c"], "roman": jp, "keys": SY.keys(jp, "yue-jyutping") if jp else {}})
    return out


def apply(piece, sylls, language, source="recogniser"):
    """The piece with its syllable tier rebuilt from timed syllables: each on the nearest sounding trajectory start
    (two that land on one start share it). Returns (piece, distances in seconds)."""
    starts, t = [], 0.0
    for pi, ph in enumerate(piece["phraseGrid"][0]):
        for tr in ph["trajectoryGrid"][0]:
            if tr["id"] != 12:
                starts.append((t, pi, tr["uniqueId"]))
            t += tr["durTot"]
    if not starts or not sylls:
        return piece, []
    for ph in piece["phraseGrid"][0]:
        ph["syllables"] = []
    ts, used, dist = [s[0] for s in starts], {}, []
    for s in sylls:
        k = bisect.bisect_left(ts, s["t"])
        c = min([x for x in (k - 1, k) if 0 <= x < len(ts)], key=lambda x: abs(ts[x] - s["t"]))
        dist.append(abs(ts[c] - s["t"]))
        if c in used:
            used[c]["orthography"] += s["text"]
            if s["roman"]:
                used[c]["romanization"] = (used[c]["romanization"] + " " + s["roman"]).strip()
            continue
        keys = s["keys"]
        e = {"anchor": {"traj": starts[c][2], "t": 0}, "orthography": s["text"], "romanization": s["roman"],
             "lyric": {"vowel": keys.get("nucleus"), "source": source}}
        e.update({k2: v for k2, v in keys.items() if v})
        used[c] = e
        piece["phraseGrid"][0][starts[c][1]]["syllables"].append(e)
    if language in SY.PHONOLOGY:
        piece["system"] = {**(piece.get("system") or {}), "phonology": SY.PHONOLOGY[language]}
    return piece, dist


def add_lyrics(piece, stem, language, progress=lambda *a, **k: None):
    """Recognise, align, rebuild the tier. On any failure the piece comes back as it was, with the reason."""
    if language not in LANGS:
        return piece, {"lyrics": "unsupported"}
    try:
        wav = _load(stem)
        progress("lyrics", 0, 1)
        heard = recognise(wav, language, progress)
        aligned = align(wav, heard, language)
        sylls = {"hin": _hindi, "yue-jyutping": _cantonese, "kmr-script_latin": _kurmanji}[language](aligned)
        if not sylls:
            return piece, {"lyrics": "none heard"}
        piece, dist = apply(piece, sylls, language)
        d = np.array(dist)
        extra = {}
        if any("verdicts" in u for u in heard):
            from collections import Counter
            extra = {"lyric_raw_lines": [u["raw"] for u in heard],
                     "lyric_words": dict(Counter(v for u in heard for v in u.get("verdicts", [])))}
        return piece, {**extra, "lyrics": "ok", "lyric_lines": [u["text"] for u in heard], "lyric_syllables": len(sylls),
                       "lyric_marks": sum(len(ph["syllables"]) for ph in piece["phraseGrid"][0]),
                       "lyric_within_150ms": float((d <= 0.15).mean()), "lyric_over_300ms": int((d > 0.3).sum())}
    except Exception as e:                                    # noqa: BLE001
        return piece, {"lyrics": f"failed: {type(e).__name__}: {e}"}
