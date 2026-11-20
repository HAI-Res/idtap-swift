"""The student backend (amortized refiner with border, syllable and loudness heads): a vocal stem in,
an IDTAP piece (dict) out. One forward pass per 8 s window, then the proposer's decoder. From
blind-borders/student_piece.py; the atsl code is found on ATSL_SRC (a pinned copy of src/)."""
from __future__ import annotations

import json, os, sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import soundfile as sf
import torch

WIN_S, MARGIN_S = 8.0, 1.0


def transcribe(stem, tonic, title, ckpt, thresholds=None, lam=0.05, female=False, duration=None, progress=lambda *a, **k: None,
               raga=None, language=None):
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
    seqs = decode(out, DecodeConfig(breakpoint_threshold=a.bp_thr, vibrato_threshold=a.vib_thr), a.tonic)
    pb = torch.sigmoid(out["border"][0]).numpy()                              # (2, T)
    gain = out["gain"][0].numpy() * 20.0                                      # dB re the loud level
    T = pb.shape[1]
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
    syl_times = []
    for q in seqs:
        times, lf = np.asarray(q.times, float), np.asarray(q.log_freqs, float)
        if len(times) < 2:
            continue
        n_dots += len(times)
        rows, hv = q.vib_rows(), q.has_vibrato()
        fr = np.clip(np.round(times * 100).astype(int), 0, T - 1)
        near = lambda c, f: float(pb[c, max(f - 2, 0):f + 3].max())            # noqa: E731
        starts = [0] + [i for i in range(1, len(times) - 1)
                        if near(0, fr[i]) >= a.border_thr or hv[i] or hv[i - 1] or q.type_ids[i] != 1 or q.type_ids[i - 1] != 1]
        starts = sorted(set(starts))
        if times[0] > prev_end + 1e-6:
            chunks.extend(sts(times=[prev_end, float(times[0])], log_freqs=[None, None], types=["silent"]))
        for b0, b1 in zip(starts, starts[1:] + [len(times) - 1]):
            ty = ["vibrato" if hv[i] else names[int(q.type_ids[i])] for i in range(b0, b1)]
            vib = [({"rate": float(rows[i][0]), "extent_start": float(rows[i][1]), "extent_end": float(rows[i][2]),
                     "phase": float(rows[i][3]), "vert_offset": 0.0} if hv[i] else None) for i in range(b0, b1)]
            chunks.extend(sts(times=[float(t) for t in times[b0:b1 + 1]], log_freqs=[float(v) for v in lf[b0:b1 + 1]],
                              types=ty, slopes=[float(v) for v in q.slopes[b0:b1]], vibratos=vib, continuation=b1 - b0 > 1))
            syl = b0 == 0 or near(1, fr[b0]) >= a.syll_thr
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
        ph["syllables"] = [{"anchor": {"traj": tr["uniqueId"], "t": 0}, "orthography": syl_at[tr["uniqueId"]] or "·",
                            "romanization": "", "lyric": {"source": "model"}}
                           for tr in ph["trajectoryGrid"][0] if tr["uniqueId"] in syl_at]
    sung = sum(float(q.times[-1] - q.times[0]) for q in seqs if len(q.times) > 1)
    rep = {"dots": n_dots, "trajectories": len(durs), "ids": ids, "median_ms": float(np.median(durs) * 1000) if durs else 0,
           "syllables": len(syl_at), "syllables_with_text": sum(1 for v in syl_at.values() if v), "sung_s": sung, "lam": a.lam,
           "language": language if with_text else None}
    return outj, rep

