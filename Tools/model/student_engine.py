"""The student backend (amortized refiner with border, syllable and loudness heads): a vocal stem in,
an IDTAP piece (dict) out. One forward pass per 8 s window, then the proposer's decoder. From
blind-borders/student_piece.py; the atsl code is found on ATSL_SRC (a pinned copy of src/)."""
from __future__ import annotations

import json, math, os, sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import soundfile as sf
import torch

WIN_S, MARGIN_S = 8.0, 1.0
# Orientation dots (Jon, 2026-11-20: a long curve between two dots can look wrong, and get away with it). A
# segment longer than LONG_S gets a dot wherever the student's own frame-level pitch leaves its cosine by more
# than BEND_CENTS; one longer than HOLD_S gets a dot at its worst point whatever the misfit.
LONG_S, HOLD_S, BEND_CENTS, MIN_PIECE_S = 1.0, 2.5, 20.0, 0.15


def _syllable(traj_id, text, language):
    """One PROP-8 syllable: where it starts, what was heard (orthography), and its phonemes in the pack's keys
    when the text can be read in it (syllables.keys)."""
    syl = {"anchor": {"traj": traj_id, "t": 0}, "orthography": text or "·", "romanization": "",
           "lyric": {"vowel": None, "source": "model"}}
    if text and language:
        try:
            from .syllables import keys
        except ImportError:                           # run as a plain file (the app's student_engine.py copy)
            from syllables import keys
        k = keys(text, language)
        syl.update(k)
        if k.get("nucleus"):
            syl["lyric"]["vowel"] = k["nucleus"]
    return syl


# Shapes that say something (Jon, 2026-11-21: "very long bend multiples that don't provide helpful analytical shape").
# A cosine that barely moves is a held note; a run of cosines is cut into simple bends and out-and-back pairs.
HOLD_CENTS, HOLD_S = 20.0, 0.25          # a cosine within HOLD_CENTS over at least HOLD_S is a hold (fixed)
MAX_COSINES = 2                          # cosines in one trajectory; 0 = no limit (the old behaviour)


def holds(times, lf, kinds, slopes, rows, hv, keep):
    """Cosines that do not move become fixed, and neighbouring holds at one pitch become one. keep[i]: dot i is a
    border or a syllable start and must stay. Returns the lists with merged dots removed."""
    times, lf, kinds, slopes, rows, hv, keep = (list(x) for x in (times, lf, kinds, slopes, rows, hv, keep))
    for i in range(len(kinds)):
        if kinds[i] == "cosine" and abs(lf[i + 1] - lf[i]) * 1200 <= HOLD_CENTS and times[i + 1] - times[i] >= HOLD_S:
            kinds[i] = "fixed"
    i = 0
    while i < len(kinds) - 1:
        if (kinds[i] == "fixed" and kinds[i + 1] == "fixed" and not keep[i + 1]
                and abs(lf[i + 1] - lf[i]) * 1200 <= HOLD_CENTS):
            for arr in (times, lf, keep):
                del arr[i + 1]
            for arr in (kinds, slopes, rows, hv):
                del arr[i + 1]
        else:
            i += 1
    return np.asarray(times, float), np.asarray(lf, float), kinds, slopes, rows, hv, keep


def group(kinds, border, lf=None, max_cosines=None):
    """Segments -> trajectories, as index ranges (first segment, one past the last). kinds: per segment "fixed",
    "cosine", "sloped-start", "sloped-end" or "vibrato"; border[i]: a trajectory starts at segment i (the border
    head). The shapes IDTAP has: a run of cosines (a bend, simple or multiple), one segment of any kind, a ladle
    (sloped-start, cosine), a reverse ladle (cosine, sloped-end). Anything else is cut into those.
    With `lf` (the dots' pitches) a run of cosines holds at most `max_cosines`, and two cosines share a trajectory
    only when the second turns back (out and back); a run that keeps going the same way is simple bends."""
    max_cosines = MAX_COSINES if max_cosines is None else max_cosines
    limit = lf is not None and max_cosines > 0
    out, cur = [], []                                      # cur: indices of the group being built

    def close():
        if cur:
            out.append((cur[0], cur[-1] + 1)); cur.clear()
    for i, k in enumerate(kinds):
        if border[i]:
            close()
        if k in ("fixed", "vibrato"):
            close(); out.append((i, i + 1))
        elif k == "sloped-start":
            close(); cur.append(i)
        elif k == "sloped-end":
            if cur and kinds[cur[-1]] == "cosine":
                if len(cur) > 1:                           # the cosines before the last are their own bend
                    last = cur.pop(); close(); cur.append(last)
                cur.append(i); close()
            else:
                close(); out.append((i, i + 1))
        else:                                              # cosine
            if cur and kinds[cur[0]] == "sloped-start":
                cur.append(i); close()                     # a ladle is exactly two segments
            elif limit and cur:
                j = cur[-1]
                turns = (lf[j + 1] - lf[j]) * (lf[i + 1] - lf[i]) < 0
                if len(cur) >= max_cosines or not turns:
                    close()
                cur.append(i)
            else:
                cur.append(i)
    close()
    return out


def orient(times, lf, types, slopes, rows, hv, curve):
    """Insert dots into over-long cosine segments. curve(t0, t1) -> (frame times, log-freqs) of the student's
    pitch track. Returns the six lists with the new dots in; vibrato and non-cosine segments are left alone."""
    times, lf, types, slopes, rows, hv = list(times), list(lf), list(types), list(slopes), list(rows), list(hv)
    i, added = 0, 0
    while i < len(times) - 1:
        t0, t1 = times[i], times[i + 1]
        if t1 - t0 > LONG_S and int(types[i]) == 1 and not hv[i]:
            ft, fl = curve(t0 + MIN_PIECE_S, t1 - MIN_PIECE_S)
            if len(ft):
                x = (ft - t0) / (t1 - t0)
                cos = lf[i] + (lf[i + 1] - lf[i]) * (1 - np.cos(np.pi * x)) / 2
                dev = np.abs(fl - cos) * 1200
                k = int(np.argmax(dev))
                if dev[k] > BEND_CENTS or t1 - t0 > HOLD_S:
                    if dev[k] <= BEND_CENTS:                 # a true hold: the dot goes in the middle
                        k = len(ft) // 2
                    times.insert(i + 1, float(ft[k])); lf.insert(i + 1, float(fl[k]))
                    types.insert(i + 1, 1); slopes.insert(i + 1, slopes[i]); rows.insert(i + 1, rows[i]); hv.insert(i + 1, False)
                    added += 1
                    continue                                 # look at the first half again
        i += 1
    return np.asarray(times, float), np.asarray(lf, float), types, slopes, rows, hv, added


def transcribe(stem, tonic, title, ckpt, thresholds=None, lam=0.05, female=False, duration=None, progress=lambda *a, **k: None,
               raga=None, language=None, shapes=True, lyrics=False):
    """-> (piece json dict, report). thresholds: the checkpoint's thresholds.json (calibrate_amortized.py).
    `language` (a recogniser language code the checkpoint was taught, e.g. "kmr-script_latin", "hin") turns on the
    text output of a checkpoint that has one: each syllable gets the characters the student hears in it."""
    src = os.environ.get("ATSL_SRC")
    if src and src not in sys.path:
        sys.path.insert(0, src)
    from atsl.model.amortized import AmortizedRefiner
    from atsl.model.decode import DecodeConfig, decode
    from atsl.model.features import FeatureConfig
    from atsl.model.proposer import ProposerConfig
    th = json.loads(Path(thresholds).read_text()) if thresholds else {}
    g = lambda k, d: float(th.get(k, {}).get("thr", d))                      # noqa: E731
    if duration is None:
        duration = sf.info(str(stem)).duration
    a = SimpleNamespace(ckpt=Path(ckpt), stem=Path(stem), tonic=float(tonic), lam=float(lam), duration=float(duration),
                        title=title, female=female, bp_thr=g("breakpoint", 0.5), border_thr=g("border", 0.5),
                        syll_thr=g("syllable", 0.5), vib_thr=g("vib_frames", 0.3))
    ck = torch.load(a.ckpt, map_location="cpu", weights_only=False)
    feats = FeatureConfig(pitch_plane=False)
    if hasattr(AmortizedRefiner, "from_checkpoint"):
        model = AmortizedRefiner.from_checkpoint(ck, feats)
    else:                                                    # atsl before the text output
        model = AmortizedRefiner(ProposerConfig(features=feats, width=int(ck["width"]), n_blocks=int(ck["n_blocks"])))
        model.load_state_dict(ck["model"])
    text = ck.get("text") or {}
    chars, langs = text.get("chars", []), text.get("langs", [])
    lang_id = langs.index(language) + 1 if language in langs else 0
    with_text = bool(chars) and lang_id > 0
    model.eval()
    sr, hop = int(feats.sr), feats.hop
    x, s = sf.read(str(a.stem), dtype="float32", always_2d=True); x = x.mean(axis=1)
    if s != sr:
        from math import gcd
        from scipy.signal import resample_poly
        g = gcd(sr, s); x = resample_poly(x, sr // g, s // g).astype(np.float32)
    n_frames = len(x) // hop
    keys = ("pitch_logits", "residual", "voicing", "breakpoint", "type_logits", "vib", "border", "gain") + (("phone",) if with_text else ())
    acc = {}
    core, mar = int(WIN_S * 100), int(MARGIN_S * 100)
    with torch.no_grad():
        for f0 in range(0, n_frames, core):
            a0, a1 = max(f0 - mar, 0), min(f0 + core + mar, n_frames)
            seg = torch.from_numpy(x[a0 * hop:a1 * hop].copy())
            seg = seg / seg.abs().max().clamp_min(1e-6) * 10 ** (-6 / 20)       # as in training: window peak at a fixed level
            out = (model(seg[None], torch.tensor([a.tonic]), torch.tensor([a.lam]), lang=torch.tensor([lang_id])) if with_text
                   else model(seg[None], torch.tensor([a.tonic]), torch.tensor([a.lam])))
            progress("windows", done=f0 // core + 1, total=-(-n_frames // core))
            lo, hi = f0 - a0, min(f0 + core, n_frames) - a0
            for k in keys:
                acc.setdefault(k, []).append(out[k][..., lo:hi])
    out = {k: torch.cat(v, dim=-1) for k, v in acc.items()}
    progress("decode")
    if th.get("type_bias"):                # per-shape logit offsets fitted against the teacher's proportions
        out["type_logits"] = out["type_logits"] + torch.tensor(th["type_bias"], dtype=out["type_logits"].dtype).view(1, -1, 1)
    seqs = decode(out, DecodeConfig(breakpoint_threshold=a.bp_thr, vibrato_threshold=a.vib_thr), a.tonic)
    pb = torch.sigmoid(out["border"][0]).numpy()                              # (2, T)
    gain = out["gain"][0].numpy() * 20.0                                      # dB re the loud level
    T = pb.shape[1]
    from atsl.model.proposer import bin_to_cents
    track = (math.log2(a.tonic) + bin_to_cents(out["pitch_logits"][0].argmax(0).float() + out["residual"][0].clamp(-1, 1)) / 1200).numpy()
    voiced_p = torch.sigmoid(out["voicing"][0]).numpy()

    def curve(t0, t1):
        f0, f1 = int(np.ceil(t0 * 100)), min(int(np.floor(t1 * 100)), T - 1)
        if f1 <= f0:
            return np.zeros(0), np.zeros(0)
        k = np.arange(f0, f1 + 1); k = k[voiced_p[k] > 0.5]
        return k / 100.0, track[k]
    if with_text:
        pp = torch.softmax(out["phone"][0], dim=0)                            # (classes, T)
        ph_conf, ph_id = (x.numpy() for x in pp.max(dim=0))

    def heard(t0, t1):
        """The characters the student hears between two times: confident frames, repeats collapsed."""
        if not with_text:
            return ""
        f0, f1 = int(round(t0 * 100)), min(int(round(t1 * 100)), T)
        out_c, prev = [], 0
        for k, c in zip(ph_id[f0:f1], ph_conf[f0:f1]):
            k = int(k) if c >= 0.5 else -1
            if k > 0 and k != prev:
                out_c.append(chars[k])
            if k >= 0:
                prev = k
        return "".join(out_c)[:16]

    from idtap import Instrument, Raga, reconstruct_piece, simple_trajectories_from_dots as sts
    from idtap.classes.automation import Automation
    names = {0: "fixed", 1: "cosine", 2: "sloped-start", 3: "sloped-end"}
    chunks, segs, prev_end, n_dots, n_syl = [], [], 0.0, 0, 0
    syl_times, n_orient, n_units, last_syl = [], 0, 0, -1.0
    for q in seqs:
        times, lf = np.asarray(q.times, float), np.asarray(q.log_freqs, float)
        if len(times) < 2:
            continue
        n_dots += len(times)
        rows, hv = q.vib_rows(), q.has_vibrato()
        times, lf, types, slopes, rows, hv, added = orient(times, lf, q.type_ids, q.slopes, rows, hv, curve)
        n_orient += added
        fr = np.clip(np.round(times * 100).astype(int), 0, T - 1)
        near = lambda c, f: float(pb[c, max(f - 2, 0):f + 3].max())            # noqa: E731
        kinds = ["vibrato" if hv[i] else names[int(types[i])] for i in range(len(times) - 1)]
        if shapes:
            keep = [near(0, fr[i]) >= a.border_thr or near(1, fr[i]) >= a.syll_thr for i in range(len(times))]
            times, lf, kinds, slopes, rows, hv, _ = holds(times, lf, kinds, slopes, rows, hv, keep)
            fr = np.clip(np.round(times * 100).astype(int), 0, T - 1)
        groups = group(kinds, [i > 0 and near(0, fr[i]) >= a.border_thr for i in range(len(times) - 1)],
                       lf if shapes else None)
        if times[0] > prev_end + 1e-6:
            chunks.extend(sts(times=[prev_end, float(times[0])], log_freqs=[None, None], types=["silent"]))
        for b0, b1 in groups:
            ty = kinds[b0:b1]
            n_units += b0 == 0 or near(0, fr[b0]) >= a.border_thr
            vib = [({"rate": float(rows[i][0]), "extent_start": float(rows[i][1]), "extent_end": float(rows[i][2]),
                     "phase": float(rows[i][3]), "vert_offset": 0.0} if hv[i] else None) for i in range(b0, b1)]
            chunks.extend(sts(times=[float(t) for t in times[b0:b1 + 1]], log_freqs=[float(v) for v in lf[b0:b1 + 1]],
                              types=ty, slopes=[float(v) for v in slopes[b0:b1]], vibratos=vib, continuation=b1 - b0 > 1))
            syl = b0 == 0 or (near(1, fr[b0]) >= a.syll_thr and float(times[b0]) - last_syl >= 0.06)   # one mark per onset
            if syl:
                last_syl = float(times[b0])
            n_syl += syl
            g = gain[fr[b0]:max(fr[b1], fr[b0] + 1) + 1]
            k = int(np.argmax(g))
            pts = [(0.0, g[0]), (1.0, g[-1])] if k in (0, len(g) - 1) else [(0.0, g[0]), (k / (len(g) - 1), g[k]), (1.0, g[-1])]
            segs.append((float(times[b0]), float(times[b1]), pts, bool(syl)))
            if syl:
                syl_times.append([float(times[b0]), float(times[-1])])       # runs to the next syllable, or the end of the singing
                if len(syl_times) > 1 and syl_times[-2][1] > syl_times[-1][0]:
                    syl_times[-2][1] = syl_times[-1][0]
        prev_end = float(times[-1])
    if a.duration > prev_end:
        chunks.extend(sts(times=[prev_end, a.duration], log_freqs=[None, None], types=["silent"]))
    syl_text = {round(t0, 3): heard(t0, t1) for t0, t1 in syl_times}
    raga = Raga({"name": raga or "Bhairavi", "fundamental": a.tonic, "rule_set": {"sa": True, "pa": True,
                 **{k: {"lowered": True, "raised": True} for k in ("re", "ga", "ma", "dha", "ni")}}})
    piece = reconstruct_piece(chunks, raga, Instrument.Vocal_F if a.female else Instrument.Vocal_M, title=a.title,
                              audio_id="000000000000000000000000", fundamental=a.tonic)
    piece.explicit_permissions = {"edit": [], "view": [], "publicView": False}
    by = {round(s0, 3): (s1, pts, syl) for s0, s1, pts, syl in segs}
    t, ids, durs, syl_at = 0.0, {}, [], {}
    for tj in piece.all_trajectories():
        if tj.id != 12:
            ids[tj.id] = ids.get(tj.id, 0) + 1; durs.append(tj.dur_tot)
            m = by.get(round(t, 3))
            if m and abs((m[0] - t) - tj.dur_tot) < 0.006:
                tj.automation = Automation({"values": [{"norm_time": float(xx), "value": float(np.clip(10 ** (v / 20), 0.03, 1.0))} for xx, v in m[1]]})
                if m[2]: syl_at[tj.unique_id] = syl_text.get(round(t, 3), "")
        t += tj.dur_tot
    outj = piece.to_json()
    for ph in outj["phraseGrid"][0]:
        ph["syllables"] = [_syllable(tr["uniqueId"], syl_at[tr["uniqueId"]], language if with_text else None)
                           for tr in ph["trajectoryGrid"][0] if tr["uniqueId"] in syl_at]
    if with_text:                                     # the piece names its phoneme pack: the tier is how it is sung
        try:
            from .syllables import PHONOLOGY
        except ImportError:
            from syllables import PHONOLOGY
        if language in PHONOLOGY:
            outj["system"] = {"phonology": PHONOLOGY[language]}
    n_keyed = sum(1 for ph in outj["phraseGrid"][0] for sy in ph["syllables"] if "nucleus" in sy or "onset" in sy)
    sung = sum(float(q.times[-1] - q.times[0]) for q in seqs if len(q.times) > 1)
    rep = {"dots": n_dots, "trajectories": len(durs), "ids": ids, "median_ms": float(np.median(durs) * 1000) if durs else 0,
           "syllables": len(syl_at), "syllables_with_text": sum(1 for v in syl_at.values() if v), "syllables_with_phonemes": n_keyed, "sung_s": sung, "lam": a.lam, "orientation_dots": n_orient, "units": int(n_units),
           "language": language if with_text else None}
    if lyrics and language:          # the words, from a recogniser that knows the language, replace the tier's text
        try:
            from .lyrics import add_lyrics
        except ImportError:
            from lyrics import add_lyrics
        outj, lrep = add_lyrics(outj, str(stem), language, progress)
        rep.update(lrep)
        if lrep.get("lyrics") == "ok":
            rep["syllables"] = lrep["lyric_marks"]; rep["syllables_with_text"] = lrep["lyric_marks"]
    return outj, rep

