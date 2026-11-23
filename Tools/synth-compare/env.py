"""Level around syllable starts, by consonant class: synth against the separated original.
   python env.py SYNTH.wav STEM.wav PIECE.json"""
import json, sys, collections, numpy as np, soundfile as sf
from scipy.signal import resample_poly
syn, sr = sf.read(sys.argv[1], dtype="float32"); stem, s2 = sf.read(sys.argv[2], dtype="float32", always_2d=True)
stem = resample_poly(stem.mean(1), sr, s2).astype(np.float32)[:len(syn)]
p = json.load(open(sys.argv[3]))
CLS = {"stop-voiced": "ba da ga ḍa ja".split(), "stop-voiceless": "pa ta ka ṭa ca".split(), "aspirated": "kha cha tha pha ṭha bha dha gha jha".split(),
       "nasal": "ma na ṇa".split(), "liquid": "la ra ya va".split(), "fricative": "sa śa ṣa ha".split(), "none": [None]}
cls = {k: c for c, ks in CLS.items() for k in ks}
ev = []; t = 0.0
for ph in p["phraseGrid"][0]:
    sy = {s["anchor"]["traj"]: s for s in ph.get("syllables", [])}; tg = ph["trajectoryGrid"][0]
    for i, tr in enumerate(tg):
        s = sy.get(tr["uniqueId"])
        if s is not None and tr["id"] != 12 and t < len(syn) / sr - 0.4 and t > 0.2:
            ev.append((t, cls.get(s.get("onset"), "other"), i > 0 and tg[i - 1]["id"] != 12))
        t += tr["durTot"]
hop = int(0.005 * sr)
def env(x, hf=False):
    if hf: x = np.diff(x, prepend=0)
    n = len(x) // hop; return 10 * np.log10((x[:n * hop].reshape(n, hop) ** 2).mean(1) + 1e-10)
E1, E2, H1, H2 = env(syn), env(stem), env(syn, True), env(stem, True)
grid = np.arange(-20, 41)                       # 5 ms steps: -100 .. +200 ms
for c in CLS:
    rows = [e for e in ev if e[1] == c and e[2]]            # legato only: a consonant between two sung notes
    if len(rows) < 3: continue
    def prof(E):
        P = []
        for t0, _, _ in rows:
            k = int(t0 / 0.005); seg = E[k - 20:k + 41]
            if len(seg) == 61: P.append(seg - np.median(E[k + 20:k + 41]))     # re the vowel 100-200 ms later
        return np.median(np.array(P), 0)
    a, b = prof(E1), prof(E2); ha, hb = prof(H1), prof(H2)
    f = lambda v: " ".join(f"{x:4.0f}" for x in v[::4])
    print(f"{c} (n={len(rows)})   ms: " + " ".join(f"{g * 5:4d}" for g in grid[::4]))
    print("   level  synth " + f(a)); print("   level  orig  " + f(b)); print("   hiss   synth " + f(ha)); print("   hiss   orig  " + f(hb))
