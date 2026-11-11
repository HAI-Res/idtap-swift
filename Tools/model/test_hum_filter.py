"""Tests for hum_filter.py.

    <model home>/.venv/bin/python -m pytest Tools/model/test_hum_filter.py
    <model home>/.venv/bin/python Tools/model/test_hum_filter.py      # the same, without pytest

The tests marked known_limit are idealised signals the steadiness gate cannot tell from hum: a
synthetic tanpura whose plucks repeat exactly, and a held Sa with no real pauses. On real
recordings (2026-11-10: 4 archive tanpura mixes, 8 hum takes) the gate gets every case right; see
hum_filter's docstring. They are strict expected failures, so a change that fixes one shows up.
"""
import os
import sys

import numpy as np

try:
    import pytest
except ImportError:
    pytest = None

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hum_filter as H  # noqa: E402

SR = 16000
T = np.arange(12 * SR) / SR
NOISE = 1e-3 * np.random.default_rng(0).standard_normal(len(T))
# a voice that sings on and off (220 Hz with harmonics, glides), silent half the time
GATE = (np.sin(2 * np.pi * 0.25 * T) > 0).astype(float)
_f = 220 * 2 ** (0.2 * np.sin(2 * np.pi * 0.5 * T))
_ph = 2 * np.pi * np.cumsum(_f) / SR
VOICE = GATE * (0.3 * np.sin(_ph) + 0.1 * np.sin(2 * _ph) + 0.05 * np.sin(3 * _ph))


def mains(f0, level=0.005):
    return level * np.sin(2 * np.pi * f0 * T) + 0.4 * level * np.sin(2 * np.pi * 2 * f0 * T + 1)


def tanpura(sa=104.0, level=0.02, seed=1):
    """A plucked drone that plays through the pauses: Pa, Sa, Sa, low Sa, one pluck every 0.8 s, each
    a decaying string with many harmonics and a slightly different strength."""
    rng = np.random.default_rng(seed)
    out = np.zeros(len(T))
    strings = (1.5 * sa / 2, sa, sa, sa / 2)
    for k, t0 in enumerate(np.arange(0, T[-1], 0.8)):
        f = strings[k % 4] * (1 + 0.001 * rng.standard_normal())
        i0 = int(t0 * SR)
        tt = T[i0:] - t0
        env = level * rng.uniform(0.6, 1.4) * np.exp(-tt / 1.2)
        out[i0:] += env * sum(np.sin(2 * np.pi * h * f * tt) / h for h in range(1, 12))
    return out


def known_limit(reason):
    def mark(fn):
        fn.known_limit = reason
        return pytest.mark.xfail(reason=reason, strict=True)(fn) if pytest else fn
    return mark


def as32(*parts):
    return np.sum(parts, axis=0).astype(np.float32)


def test_no_hum_in_a_clean_voice():
    assert H.detect(as32(VOICE, NOISE), SR) == []


def _check_hum_removed(f0):
    hum = mains(f0)
    y = as32(VOICE, NOISE, hum)
    found = H.detect(y, SR)
    assert len(found) >= 2 and abs(found[0] - f0) <= 1 and abs(found[1] - 2 * f0) <= 1, found
    out = H.remove(y, SR, found)
    pauses = GATE == 0
    before = np.sqrt(np.mean((y[pauses] - NOISE[pauses]) ** 2))
    after = np.sqrt(np.mean((out[pauses] - NOISE[pauses]) ** 2))
    assert after < before / 10, (before, after)
    sung = GATE == 1
    change = np.sqrt(np.mean((out[sung] - y[sung] + hum[sung]) ** 2)) / np.sqrt(np.mean(VOICE[sung] ** 2))
    assert change < 0.01, change


def test_50_hz_hum():
    _check_hum_removed(50.0)


def test_60_hz_hum():
    _check_hum_removed(60.0)


def test_58_hz_hum():
    _check_hum_removed(58.0)        # Raymond's Memorial Dr takes


def test_hum_removed_at_the_edges():
    """filtfilt's default few samples of padding left the notches settling, and hum, in the first
    and last few hundred ms: about 48% of the hum stayed. Padding by sr/NOTCH_WIDTH_HZ leaves about
    16%; a 2 Hz notch cannot settle faster than that."""
    hum = mains(58.0)
    y = as32(VOICE, NOISE, hum)
    out = H.remove(y, SR, H.detect(y, SR))
    for edge in (slice(0, int(0.3 * SR)), slice(len(T) - int(0.3 * SR), len(T))):
        left = np.sqrt(np.mean((out[edge] - y[edge] + hum[edge]) ** 2))
        assert left < 0.25 * np.sqrt(np.mean(hum[edge] ** 2)), left


@known_limit('a synthetic tanpura repeats exactly, so its low Sa is as steady as hum')
def test_a_tanpura_through_the_pauses_is_not_hum():
    for sa in (65.0, 104.0, 130.0):
        assert H.detect(as32(VOICE, NOISE, tanpura(sa)), SR) == [], sa


@known_limit('the low Sa (52 Hz) of the synthetic tanpura is steady and louder than the hum')
def test_hum_under_a_louder_tanpura_is_still_found():
    found = H.detect(as32(VOICE, NOISE, tanpura(104.0), mains(60.0)), SR)
    assert found and abs(found[0] - 60.0) <= 1, found


@known_limit('a held Sa in the quietest stretches of a take with no pauses looks steady')
def test_a_take_with_no_pauses():
    """Singing all the way through, with a held Sa (drifting a few cents, louder and softer) in the
    quietest stretches: the quiet frames are singing, and the held Sa is not hum."""
    rng = np.random.default_rng(2)
    seg = 2 * SR
    y = np.zeros(len(T))
    for k, i0 in enumerate(range(0, len(T), seg)):
        tt = T[i0:i0 + seg] - T[i0]
        if k % 2:
            f = 110.0 * 2 ** (rng.uniform(-20, 20) / 1200 + 0.003 * np.sin(2 * np.pi * 5.5 * tt))
            amp = 0.05 * 10 ** (rng.uniform(-6, 6) / 20)
        else:
            f = 165.0 * 2 ** (0.2 * np.sin(2 * np.pi * 0.7 * tt))
            amp = 0.3
        ph = 2 * np.pi * np.cumsum(f) / SR
        y[i0:i0 + seg] = amp * (np.sin(ph) + 0.4 * np.sin(2 * ph) + 0.2 * np.sin(3 * ph))
    assert H.detect(as32(y, NOISE), SR) == []


@known_limit('with gated pauses the quiet frames are sung, and the synthetic drone is steady')
def test_noise_gated_pauses_with_a_drone_under_the_singing():
    """Pauses gated to digital silence: the quiet frames are the quietest sung ones, with the drone."""
    y = GATE * (VOICE + NOISE + tanpura(104.0))
    assert H.detect(y.astype(np.float32), SR) == []


if __name__ == '__main__':
    failed = 0
    for name, fn in list(globals().items()):
        if name.startswith('test_') and callable(fn):
            limit = getattr(fn, 'known_limit', None)
            try:
                fn()
            except AssertionError as e:
                if limit:
                    print('xfail', name, '-', limit)
                else:
                    failed += 1
                    print('FAIL ', name, e)
                continue
            if limit:
                failed += 1
                print('XPASS', name, '- passes now; drop its known_limit mark')
            else:
                print('ok   ', name)
    sys.exit(1 if failed else 0)
