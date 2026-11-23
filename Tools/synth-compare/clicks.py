"""Clicks in a synthesised voice and how it compares with the separated original.
   python clicks.py SYNTH.wav STEM.wav PIECE.json [T1]"""
import json, sys, numpy as np, soundfile as sf
from scipy.signal import resample_poly, stft
syn, sr = sf.read(sys.argv[1], dtype="float32"); stem, s2 = sf.read(sys.argv[2], dtype="float32", always_2d=True)
stem = stem.mean(1); stem = resample_poly(stem, sr, s2).astype(np.float32)[:len(syn)] if s2 != sr else stem[:len(syn)]
p = json.load(open(sys.argv[3]))
# events: trajectory starts with what is there
ev = []; t = 0.0
for ph in p["phraseGrid"][0]:
    sy = {s["anchor"]["traj"]: s for s in ph.get("syllables", [])}
    tg = ph["trajectoryGrid"][0]
    for i, tr in enumerate(tg):
        s = sy.get(tr["uniqueId"])
        ev.append((t, tr["id"], tr["durTot"], s.get("onset") if s else None, bool(s), tg[i - 1]["id"] if i else 12))
        t += tr["durTot"]
THR = 4.0
def clicks(x):
    """Times where the sample-to-sample jump is far above what the surrounding 20 ms carry."""
    d = np.abs(np.diff(x)); hop = int(0.001 * sr); n = len(d) // hop
    pk = d[:n * hop].reshape(n, hop).max(1)
    med = np.array([np.median(pk[max(0, i - 20):i + 21]) for i in range(n)])
    lvl = np.sqrt(np.convolve(x[:n * hop] ** 2, np.ones(int(0.05 * sr)) / (0.05 * sr), "same"))[::hop][:n]
    idx = np.where((pk > THR * (med + 1e-5)) & (pk > 0.15 * (lvl + 1e-4)))[0]
    out = []
    for i in idx:
        if not out or i - out[-1][0] > 15: out.append((i, pk[i] / (med[i] + 1e-5)))
    return [(i * 0.001, r) for i, r in out]
cs, co = clicks(syn), clicks(stem)
dur = len(syn) / sr
print(f"clicks: synth {len(cs)} ({len(cs) / dur * 60:.0f}/min), original {len(co)} ({len(co) / dur * 60:.0f}/min)")
import collections
kinds = collections.Counter(); ex = collections.defaultdict(list)
ts = np.array([e[0] for e in ev]); ends = ts + np.array([e[2] for e in ev])
for tc, r in cs:
    k = int(np.searchsorted(ts, tc + 0.002) - 1); e = ev[max(k, 0)]
    since, to_end = tc - e[0], e[0] + e[2] - tc
    where = "start" if since < 0.015 else ("end" if to_end < 0.015 else ("onset<0.2s" if since < 0.2 and e[4] else "inside"))
    label = (where, "silent" if e[1] == 12 else ("syll:" + str(e[3]) if e[4] else "no-syll"), "after-silence" if e[5] == 12 else "legato")
    kinds[label] += 1; ex[label].append(round(tc, 3))
for k, n in kinds.most_common(14): print(f"  {n:4d} {k} e.g. {ex[k][:4]}")
# spectral match: log-mel-ish band energies, level-normalised, on frames where both sound
def bands(x):
    f, tt, Z = stft(x, sr, nperseg=1024, noverlap=1024 - 480); P = np.abs(Z) ** 2
    edges = np.geomspace(100, 10000, 25); B = np.stack([P[(f >= a) & (f < b)].sum(0) for a, b in zip(edges[:-1], edges[1:])])
    return 10 * np.log10(B + 1e-10)
A, B = bands(syn), bands(stem); n = min(A.shape[1], B.shape[1]); A, B = A[:, :n], B[:, :n]
la, lb = A.max(0), B.max(0); both = (la > la.max() - 40) & (lb > lb.max() - 40)
A2, B2 = A[:, both] - A[:, both].mean(0), B[:, both] - B[:, both].mean(0)
print(f"spectral shape distance (dB, RMS over bands, frames where both sound: {both.mean() * 100:.0f}%): {np.sqrt(((A2 - B2) ** 2).mean()):.1f}")
lo = lambda x: 10 * np.log10((np.abs(np.fft.rfft(x))[: int(150 * len(x) / sr)] ** 2).sum() / (np.abs(np.fft.rfft(x)) ** 2).sum() + 1e-12)
print(f"energy below 150 Hz: synth {lo(syn):.0f} dB, original {lo(stem):.0f} dB of the total")
print("mean band difference synth - original (dB), low to high:", np.round((A2 - B2).mean(1), 0).astype(int).tolist())
print(f"synth sounding while original silent: {((la > la.max() - 40) & ~(lb > lb.max() - 40)).mean() * 100:.0f}% of frames; original sounding while synth silent: {(~(la > la.max() - 40) & (lb > lb.max() - 40)).mean() * 100:.0f}%")
