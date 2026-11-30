"""Syllable text -> the keys of an IDTAP phoneme pack (contract PROP-8): onset, nucleus, coda, tone.

The packs are copies of idtap-contract's (idtap-swift Sources/IDTAPCore/Packs). A syllable that cannot be read in
its pack keeps its text only: `keys` returns {}.

    keys("wa", "kmr-script_latin")  -> {"onset": "w", "nucleus": "a"}
    keys("बा", "hin")               -> {"onset": "ba", "nucleus": "ā"}
    keys("han2", "yue-jyutping")    -> {"onset": "h", "nucleus": "a", "coda": "n", "tone": "2"}
"""
from __future__ import annotations

import json
import unicodedata
from functools import lru_cache
from pathlib import Path

# recogniser language (what the student is conditioned on) -> system.phonology
PHONOLOGY = {"kmr-script_latin": "kurmanji", "hin": "hindi-urdu", "yue-jyutping": "jyutping"}

MATRA = {"ा": "ā", "ि": "i", "ी": "ī", "ु": "u", "ू": "ū", "े": "ē", "ै": "ai", "ो": "ō", "ौ": "au"}
VIRAMA = "्"


@lru_cache(maxsize=None)
def pack(pack_id: str) -> dict:
    here = Path(__file__).parent
    dirs = [here / "packs", here.parent / "packs", here.parent.parent / "Sources" / "IDTAPCore" / "Packs"]
    # In a built app this file is Resources/model/syllables.py and the packs ship inside IDTAPCore's SwiftPM
    # resource bundle: Resources/idtap-swift_IDTAPCore.bundle/Contents/Resources/Packs (macOS), .../Packs (iOS).
    for b in sorted(here.parent.glob("*IDTAPCore.bundle")):
        dirs += [b / "Contents" / "Resources" / "Packs", b / "Packs"]
    for d in dirs:
        if (d / f"{pack_id}.json").exists():
            return json.loads((d / f"{pack_id}.json").read_text())
    raise FileNotFoundError(f"phoneme pack {pack_id} (looked in {', '.join(str(d) for d in dirs)})")


def _cluster(ks):
    return ks[0] if len(ks) == 1 else list(ks)


def _latin(text: str, p: dict) -> dict:
    """Kurmanji: letters; the first vowel is the nucleus, consonants before it the onset, a final consonant run the coda."""
    text = unicodedata.normalize("NFC", text.lower())
    cons = sorted(p["consonants"], key=len, reverse=True)
    toks, i = [], 0
    while i < len(text):
        k = next((c for c in cons if text.startswith(c, i)), None)
        if k:
            toks.append(("c", k)); i += len(k)
        elif text[i] in p["vowels"]:
            toks.append(("v", text[i])); i += 1
        else:
            i += 1
    vi = [n for n, (kind, _) in enumerate(toks) if kind == "v"]
    if not vi:
        return {}                                             # no vowel: the pack needs a nucleus
    out = {"nucleus": toks[vi[0]][1]}
    onset = [k for kind, k in toks[:vi[0]]]
    if onset:
        out["onset"] = _cluster(onset)
    coda = [k for kind, k in toks[vi[-1] + 1:]] if len(vi) == 1 else []
    if coda:
        out["coda"] = _cluster(coda)
    return out


def _devanagari(text: str, p: dict) -> dict:
    """Hindi/Urdu in Devanagari: the first consonant letter is the onset; its matra, or the inherent a, the nucleus;
    an independent vowel is a nucleus with no onset; a consonant after the nucleus is the coda."""
    cons = {e["display"]["Deva"]: k for k, e in p["consonants"].items() if e.get("display", {}).get("Deva")}
    vow = {e["display"]["Deva"]: k for k, e in p["vowels"].items() if e.get("display", {}).get("Deva")}
    text = unicodedata.normalize("NFC", text)
    out, i, n = {}, 0, len(text)
    while i < n and "nucleus" not in out:
        ch = text[i]
        if ch in vow and "onset" not in out:
            out["nucleus"] = vow[ch]; i += 1
        elif ch in cons and "onset" not in out:
            out["onset"] = cons[ch]; i += 1
            if i < n and text[i] in MATRA:
                out["nucleus"] = MATRA[text[i]]; i += 1
            elif i < n and text[i] == VIRAMA:
                i += 1                                        # a bare consonant: no vowel
                break
            else:
                out["nucleus"] = "a"                          # the inherent vowel
        elif ch in MATRA and "onset" not in out:
            out["nucleus"] = MATRA[ch]; i += 1                # a matra with its consonant on the syllable before
        else:
            i += 1
    if "nucleus" in out:
        rest = [cons[c] for c in text[i:] if c in cons]
        if rest and not any(c in MATRA or c in vow for c in text[i:]):
            out["coda"] = rest[0]
    return {k: v for k, v in out.items() if v in p["consonants"] or v in p["vowels"]} if out else {}


def _jyutping(text: str, p: dict) -> dict:
    s = text.strip().lower().split(" ")[0] if text.strip() else ""
    tone = s[-1] if s[-1:].isdigit() else None
    s = s.rstrip("0123456789")
    if not s:
        return {}
    for k in sorted(p["consonants"], key=len, reverse=True) + [""]:
        if s.startswith(k) and s[len(k):] in p["finals"]:
            f = p["finals"][s[len(k):]]
            out = {"onset": k or None, "nucleus": f["nucleus"], "coda": f["coda"], "tone": tone if tone in p["tones"] else None}
            return {a: b for a, b in out.items() if b}
    return {}


def keys(text: str, language: str) -> dict:
    """The pack keys of one syllable's text, or {} when it cannot be read in the pack."""
    pid = PHONOLOGY.get(language)
    if not pid or not text or text == "·":
        return {}
    p = pack(pid)
    return {"kurmanji": _latin, "hindi-urdu": _devanagari, "jyutping": _jyutping}[pid](text, p)
