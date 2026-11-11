"""Find and remove steady hum (mains, fridge, fan: a low tone and its harmonics) before transcribing.

Why: the phrase cutter decides where someone sings from pyin voicing and a loudness gate 50 dB
below the loud level. A steady hum 30 dB down passes both, so pauses count as singing, phrases
are not cut, and the model transcribes the hum (2026-11-09, "100 Memorial Dr 120": a 58 Hz hum at
-46 dBFS; with it notched out, 8 phrases at the real pauses and no stray low notes).

How: the quietest 15% of 50 ms frames are where nobody sings. Their average spectrum (1 Hz bins)
shows hum as a narrow peak standing well above its neighbourhood. The strongest such peak
between 40 and 130 Hz is the hum's fundamental; it and each harmonic up to 500 Hz that also
stands out are removed with 2 Hz wide zero-phase notches, so sung notes a semitone away are
untouched. A recording without such a peak is returned unchanged.

Hum is steady; a drone is not. A tanpura's Sa or Pa can also stand out in the quiet frames (it
plays through the pauses), and so can a singer's held Sa in a take with no pauses. So the
fundamental must also be steady: a peak in nearly every quiet window (PRESENT_SHARE), at a
level that varies little between them (LEVEL_SD_DB). Measured 2026-11-10: real hum (Raymond's
Memorial Dr takes, 58 Hz; two archive recordings, 50 Hz) is present in 100% of quiet windows
with a level SD of 1.8-4.4 dB; tanpura peaks in four archive mixes (80-104 Hz) in 50-88%, with
7.3-16.8 dB. A perfectly steady electronic drone (a shruti box) would still pass as hum; use
--hum-filter off for those.
"""
import numpy as np
from scipy.signal import filtfilt, iirnotch

FUND_RANGE = (40.0, 130.0)
MAX_HARMONIC_HZ = 500.0
FUND_PROMINENCE_DB = 12.0       # the fundamental must stand this far above its neighbourhood
HARM_PROMINENCE_DB = 6.0
NOTCH_WIDTH_HZ = 2.0
QUIET_SHARE = 0.15
PRESENT_SHARE = 0.95            # the fundamental stands out (>= HARM_PROMINENCE_DB) in this share of quiet windows
LEVEL_SD_DB = 6.0               # and its level varies at most this much between them
BAND_HZ = (30, 520)             # the part of each quiet window's spectrum kept for the steadiness test


def quiet_spectrum(y, sr, per_window=False):
    """(freqs, dB) of the quietest frames' average power spectrum, 1 Hz bins. With per_window, also
    each quiet window's own dB spectrum between BAND_HZ (rows), for the steadiness test."""
    hop = int(0.05 * sr)
    n = len(y) // hop
    if n < 20:
        return None
    rms = np.sqrt(np.mean(y[:n * hop].reshape(n, hop) ** 2, axis=1))
    live = rms > 1e-6                                       # skip digital silence
    if live.sum() < 20:
        return None
    cut = np.quantile(rms[live], QUIET_SHARE)
    idx = np.where(live & (rms <= cut))[0]
    nfft = sr                                               # 1 Hz bins
    win = np.hanning(nfft)
    acc, count, rows = np.zeros(nfft // 2 + 1), 0, []
    for i in idx:                                           # a 1 s window centred on each quiet frame
        c = i * hop + hop // 2
        a, b = c - nfft // 2, c + nfft // 2
        if a < 0 or b > len(y):
            continue
        power = np.abs(np.fft.rfft(y[a:b] * win)) ** 2
        acc += power
        count += 1
        if per_window:
            rows.append(10 * np.log10(power[BAND_HZ[0]:BAND_HZ[1] + 1] + 1e-20))
    if count < 5:
        return None
    freqs, db = np.fft.rfftfreq(nfft, 1 / sr), 10 * np.log10(acc / count + 1e-20)
    if per_window:
        return freqs, db, np.array(rows)
    return freqs, db


def steadiness(freqs, rows, f):
    """(share of quiet windows where the peak near f stands out, SD of its level in dB) over the
    per-window spectra from quiet_spectrum(per_window=True)."""
    band = freqs[BAND_HZ[0]:BAND_HZ[1] + 1]
    present, levels = [], []
    for db in rows:
        p, at = prominence(band, db, f)
        present.append(p >= HARM_PROMINENCE_DB)
        levels.append(db[int(round(at)) - BAND_HZ[0]])
    return float(np.mean(present)), float(np.std(levels))


def prominence(freqs, db, f, half=12.0):
    """How far the peak near f (±1.5 Hz) stands above the median of its ±half Hz surroundings, dB."""
    near = np.abs(freqs - f) <= 1.5
    around = (np.abs(freqs - f) <= half) & ~(np.abs(freqs - f) <= 3.0)
    if not near.any() or not around.any():
        return 0.0, f
    k = np.argmax(np.where(near, db, -np.inf))
    return float(db[k] - np.median(db[around])), float(freqs[k])


def detect(y, sr):
    """Hum frequencies to remove (fundamental first), or [] when there is no steady hum."""
    spec = quiet_spectrum(y, sr, per_window=True)
    if spec is None:
        return []
    freqs, db, rows = spec
    band = (freqs >= FUND_RANGE[0]) & (freqs <= FUND_RANGE[1])
    peaks = {}                                              # peak frequency -> prominence
    for f in freqs[band]:
        p, at = prominence(freqs, db, f)
        if p >= FUND_PROMINENCE_DB:
            peaks[at] = max(p, peaks.get(at, 0.0))
    # strongest first; the first steady one is the hum (a drone can stand out more than the hum does)
    best_f = None
    for f in sorted(peaks, key=lambda k: peaks[k], reverse=True):
        share, sd = steadiness(freqs, rows, f)
        if share >= PRESENT_SHARE and sd <= LEVEL_SD_DB:
            best_f = f
            break
    if best_f is None:
        return []                                           # nothing steady: a drone or a held note, not hum
    out = [best_f]
    k = 2
    while best_f * k <= MAX_HARMONIC_HZ:
        p, at = prominence(freqs, db, best_f * k)
        if p >= HARM_PROMINENCE_DB:
            out.append(at)
        k += 1
    return out


def remove(y, sr, freqs):
    """y with a NOTCH_WIDTH_HZ notch at each frequency (zero phase). filtfilt's default padding is
    a few samples, so a notch this narrow would still be settling for the first and last few hundred
    ms and leave hum there; pad by about one time constant's worth of samples instead."""
    out = np.asarray(y, dtype=np.float64)
    padlen = min(len(out) - 1, int(sr / NOTCH_WIDTH_HZ))
    for f in freqs:
        b, a = iirnotch(f, Q=f / NOTCH_WIDTH_HZ, fs=sr)
        out = filtfilt(b, a, out, padlen=padlen)
    return out.astype(np.float32)


def removed_dbfs(y, filtered):
    """Level of what the notches took out, dB re full scale."""
    d = np.asarray(y, dtype=np.float64) - np.asarray(filtered, dtype=np.float64)
    return float(20 * np.log10(np.sqrt(np.mean(d ** 2)) + 1e-12))
