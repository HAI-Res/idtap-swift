"""Checks for hum_filter.py:  <model home>/.venv/bin/python Tools/model/test_hum_filter.py"""
import sys, os
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hum_filter as H

SR = 16000
rng = np.random.default_rng(0)
t = np.arange(12 * SR) / SR
# a voice that sings on and off (220 Hz with harmonics, 0.3 s glides), over faint noise
gate = (np.sin(2 * np.pi * 0.25 * t) > 0).astype(float)
f = 220 * 2 ** (0.2 * np.sin(2 * np.pi * 0.5 * t))
phase = 2 * np.pi * np.cumsum(f) / SR
voice = gate * (0.3 * np.sin(phase) + 0.1 * np.sin(2 * phase) + 0.05 * np.sin(3 * phase))
noise = 1e-3 * rng.standard_normal(len(t))


def check(name, cond):
    print(('ok   ' if cond else 'FAIL ') + name)
    return cond


ok = True
clean = (voice + noise).astype(np.float32)
ok &= check('no hum found in a clean voice', H.detect(clean, SR) == [])
for mains in (50.0, 60.0, 58.0):
    hum = 0.005 * np.sin(2 * np.pi * mains * t) + 0.002 * np.sin(2 * np.pi * 2 * mains * t + 1)
    y = (voice + noise + hum).astype(np.float32)
    found = H.detect(y, SR)
    ok &= check(f'{mains:.0f} Hz hum found with its harmonic ({found})',
                len(found) >= 2 and abs(found[0] - mains) <= 1 and abs(found[1] - 2 * mains) <= 1)
    out = H.remove(y, SR, found)
    pauses = gate == 0
    before = np.sqrt(np.mean((y[pauses] - noise[pauses]) ** 2))
    after = np.sqrt(np.mean((out[pauses] - noise[pauses]) ** 2))
    ok &= check(f'  removed: hum in the pauses {20 * np.log10(before):.0f} -> {20 * np.log10(after + 1e-12):.0f} dBFS', after < before / 10)
    sung = gate == 1
    change = np.sqrt(np.mean((out[sung] - y[sung] + hum[sung]) ** 2)) / np.sqrt(np.mean(voice[sung] ** 2))
    ok &= check(f'  the voice is untouched (relative change {change:.4f})', change < 0.01)
sys.exit(0 if ok else 1)
