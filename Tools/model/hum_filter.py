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
"""
import numpy as np
from scipy.signal import filtfilt, iirnotch

FUND_RANGE = (40.0, 130.0)
MAX_HARMONIC_HZ = 500.0
FUND_PROMINENCE_DB = 12.0       # the fundamental must stand this far above its neighbourhood
HARM_PROMINENCE_DB = 6.0
NOTCH_WIDTH_HZ = 2.0
QUIET_SHARE = 0.15


def quiet_spectrum(y, sr):
    """(freqs, dB) of the quietest frames' average power spectrum, 1 Hz bins."""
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
    acc, count = np.zeros(nfft // 2 + 1), 0
    for i in idx:                                           # a 1 s window centred on each quiet frame
        c = i * hop + hop // 2
        a, b = c - nfft // 2, c + nfft // 2
        if a < 0 or b > len(y):
            continue
        acc += np.abs(np.fft.rfft(y[a:b] * win)) ** 2
        count += 1
    if count < 5:
        return None
    return np.fft.rfftfreq(nfft, 1 / sr), 10 * np.log10(acc / count + 1e-20)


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
    spec = quiet_spectrum(y, sr)
    if spec is None:
        return []
    freqs, db = spec
    band = (freqs >= FUND_RANGE[0]) & (freqs <= FUND_RANGE[1])
    best, best_f = 0.0, None
    for f in freqs[band]:
        p, at = prominence(freqs, db, f)
        if p > best:
            best, best_f = p, at
    if best_f is None or best < FUND_PROMINENCE_DB:
        return []
    out = [best_f]
    k = 2
    while best_f * k <= MAX_HARMONIC_HZ:
        p, at = prominence(freqs, db, best_f * k)
        if p >= HARM_PROMINENCE_DB:
            out.append(at)
        k += 1
    return out


def remove(y, sr, freqs):
    """y with a NOTCH_WIDTH_HZ notch at each frequency (zero phase)."""
    out = np.asarray(y, dtype=np.float64)
    for f in freqs:
        b, a = iirnotch(f, Q=f / NOTCH_WIDTH_HZ, fs=sr)
        out = filtfilt(b, a, out)
    return out.astype(np.float32)


def removed_dbfs(y, filtered):
    """Level of what the notches took out, dB re full scale."""
    d = np.asarray(y, dtype=np.float64) - np.asarray(filtered, dtype=np.float64)
    return float(20 * np.log10(np.sqrt(np.mean(d ** 2)) + 1e-12))
