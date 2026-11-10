"""Make a voice preset from a recording, for the IDTAP app's Klatt voice.

Runs the pinned two-pass Klatt predictor (atsl_pin.py; HAI-Res/autotranscribe-synth-loss
scripts/singer_preset.py, Jon Myers) on the recording after removing steady hum
(hum_filter.py), and writes atsl's preset JSON. Run with <model home>/atsl/.venv/bin/python.
stdout carries one JSON event per line; everything else goes to stderr.

    python idtap_voice_preset.py --audio take.m4a --out take.voice.json --name "Take 2" --hum-filter auto

Exit codes: 0 ok, 2 bad arguments, 3 environment, 4 stale pin, 5 audio / too little singing, 6 failed.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import model_pin  # noqa: E402
import atsl_pin  # noqa: E402

EVENTS = sys.stdout
sys.stdout = sys.stderr


def emit(event, **kw):
    EVENTS.write(json.dumps(dict(event=event, **kw)) + '\n')
    EVENTS.flush()


def fail(code, exit_code, message):
    emit('error', code=code, message=message)
    sys.exit(exit_code)


def load(path, librosa):
    """Mono at 44.1 kHz. librosa 1.0 reads only what libsndfile reads (no m4a/aac), so anything
    else is decoded by macOS's afconvert first."""
    try:
        return librosa.load(path, sr=44100, mono=True)
    except Exception:                                               # noqa: BLE001
        with tempfile.TemporaryDirectory() as tmp:
            wav = os.path.join(tmp, 'decoded.wav')
            subprocess.run(['/usr/bin/afconvert', '-f', 'WAVE', '-d', 'LEF32', path, wav],
                           check=True, capture_output=True)
            return librosa.load(wav, sr=44100, mono=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--audio', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--name', required=True)
    ap.add_argument('--hum-filter', choices=('auto', 'off'), required=True)
    ap.add_argument('--home')
    a = ap.parse_args()
    t0 = time.perf_counter()
    home = model_pin.home_dir(a.home)
    problems = atsl_pin.verify(home)
    if problems:
        missing = [p for p in problems if p.startswith(('no ', 'missing'))]
        if missing:
            fail('not_set_up', 3, 'The voice model is not set up: ' + '; '.join(missing)
                 + '. Run: python Tools/model/atsl_pin.py update')
        fail('stale_pin', 4, 'The voice model copy no longer matches its pin: ' + '; '.join(problems))
    pin = atsl_pin.read_pin(home)
    adir = atsl_pin.atsl_dir(home)

    emit('phase', phase='load')
    import librosa
    import numpy as np
    import soundfile as sf
    import hum_filter
    try:
        y, sr = load(a.audio, librosa)
    except Exception as e:                                          # noqa: BLE001
        fail('audio', 5, f'Could not read the recording: {e}')
    hum = []
    if a.hum_filter == 'auto':
        emit('phase', phase='hum')
        hum = hum_filter.detect(y, sr)
        if hum:
            y = hum_filter.remove(y, sr, hum)
        emit('hum', hz=[round(h, 1) for h in hum])

    emit('phase', phase='preset')
    with tempfile.TemporaryDirectory() as tmp:
        wav, out = os.path.join(tmp, 'audio.wav'), os.path.join(tmp, 'preset.json')
        sf.write(wav, np.asarray(y, dtype=np.float32), sr)
        env = dict(os.environ, PYTHONPATH=os.path.join(adir, 'code', 'src'), PYTHONDONTWRITEBYTECODE='1')
        r = subprocess.run([sys.executable, os.path.join(adir, 'code', 'scripts', 'singer_preset.py'),
                            '--ckpt', os.path.join(adir, pin['checkpoint']['path']), '--name', a.name,
                            '--audio', wav, '--out', out],
                           cwd=os.path.join(adir, 'code'), env=env, stdout=sys.stderr, stderr=subprocess.PIPE, text=True)
        sys.stderr.write(r.stderr[-4000:])
        if r.returncode != 0 or not os.path.exists(out):
            tail = r.stderr.strip().splitlines()[-1:] or ['']
            if 'voiced' in r.stderr.lower() or 'chunk' in r.stderr.lower():
                fail('no_singing', 5, 'Not enough singing for a voice: it needs at least two 4-second stretches '
                                      'that are mostly sung (about 8 s of singing). ' + tail[0])
            fail('failed', 6, 'Making the voice failed: ' + tail[0])
        preset = json.load(open(out))
    preset['made_by'] = dict(atsl_commit=pin['commit'], checkpoint_sha1=pin['checkpoint']['sha1'],
                             hum_removed_hz=[round(h, 1) for h in hum], audio=os.path.basename(a.audio))
    with open(a.out + '.tmp', 'w') as f:
        json.dump(preset, f, indent=1)
    os.replace(a.out + '.tmp', a.out)
    halves = {k: [round(v['first_half'], 3), round(v['second_half'], 3)] for k, v in preset['fields'].items()
              if v.get('reliability') in ('voice', 'recording')}
    emit('done', out=a.out, render=preset['render'], chunks=preset.get('n_chunks'), halves=halves,
         seconds=round(time.perf_counter() - t0, 1))


if __name__ == '__main__':
    main()
