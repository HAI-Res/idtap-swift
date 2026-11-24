"""Make a voice preset from one or more recordings of a singer, for the IDTAP app's Klatt voice.

Runs the pinned two-pass Klatt predictor (atsl_pin.py; HAI-Res/autotranscribe-synth-loss
scripts/singer_preset.py, Jon Myers) on the recording after removing steady hum
(hum_filter.py), and writes atsl's preset JSON. Run with <model home>/atsl/.venv/bin/python.
stdout carries one JSON event per line; everything else goes to stderr.

    python idtap_voice_preset.py --audio take.m4a --out take.voice.json --name "Take 2" --hum-filter auto
    python idtap_voice_preset.py --audio a.m4a b.m4a c.m4a --out singer.voice.json --name "Raymond" --hum-filter auto

Several recordings are pooled into one voice (singer_preset.py takes them together): short takes
give few 4 s chunks each, and a voice from ~10 chunks is mostly noise in tilt and bandwidth
(traj · synth voice, 2026-11-09: three 40 s takes of one singer, same room, tilt 2.2-7.0 dB).
`done` reports the chunks used; under LOW_CHUNKS the app says so.

Exit codes: 0 ok, 2 bad arguments, 3 environment, 4 stale pin, 5 audio / too little singing, 6 failed.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import model_pin  # noqa: E402
import atsl_pin  # noqa: E402
import audio_io  # noqa: E402
import helper_guard  # noqa: E402

# Below this many 4 s chunks, tilt and bandwidth are mostly noise (about 2 minutes of singing).
LOW_CHUNKS = 30

EVENTS = sys.stdout
sys.stdout = sys.stderr


def emit(event, **kw):
    EVENTS.write(json.dumps(dict(event=event, **kw)) + '\n')
    EVENTS.flush()


def fail(code, exit_code, message):
    emit('error', code=code, message=message)
    sys.exit(exit_code)


def load(path, librosa):
    """Mono at 44.1 kHz, read the same way as the transcriber reads it (audio_io.py)."""
    return audio_io.load(path, 44100, librosa)


class Args(argparse.ArgumentParser):
    def error(self, message):                                       # bad arguments: an error event, exit 2
        fail('arguments', 2, f'Bad arguments: {message}')


def check_preset(preset):
    """What the app reads from atsl's preset, checked before it is used: an error event, not a KeyError."""
    fields = preset.get('fields') if isinstance(preset, dict) else None
    problems = []
    if not isinstance(fields, dict) or not fields:
        problems.append('no "fields"')
    else:
        for k, v in fields.items():
            if not isinstance(v, dict) or not isinstance(v.get('value', v.get('first_half')), (int, float)):
                problems.append(f'field {k!r} has no value')
    if 'render' not in (preset if isinstance(preset, dict) else {}):
        problems.append('no "render"')
    if problems:
        fail('failed', 6, 'The voice model wrote a preset the app cannot use: ' + '; '.join(problems))


def main():
    ap = Args(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--audio', required=True, nargs='+', help='recordings of one singer (pooled)')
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
                 + '. Choose File > Set Up Models… in IDTAP to install it.')
        fail('stale_pin', 4, 'The voice model copy no longer matches its pin: ' + '; '.join(problems))
    pin = atsl_pin.read_pin(home)
    adir = atsl_pin.atsl_dir(home)

    emit('phase', phase='load')
    import librosa
    import numpy as np
    import soundfile as sf
    import hum_filter
    hum_by_file = {}
    with tempfile.TemporaryDirectory() as tmp:
        wavs = []
        for i, path in enumerate(a.audio):
            try:
                y, sr = load(path, librosa)
            except Exception as e:                                  # noqa: BLE001
                fail('audio', 5, f'Could not read {os.path.basename(path)}: {e}')
            hum = []
            if a.hum_filter == 'auto':
                emit('phase', phase='hum')
                try:
                    hum = hum_filter.detect(y, sr)           # each recording its own hum (room, mic)
                    if hum:
                        y = hum_filter.remove(y, sr, hum)
                except Exception as e:                      # noqa: BLE001
                    traceback.print_exc()
                    fail('hum', 6, f'The hum check failed on {os.path.basename(path)}: {e}')
            hum_by_file[os.path.basename(path)] = [round(h, 1) for h in hum]
            wav = os.path.join(tmp, f'audio{i}.wav')
            sf.write(wav, np.asarray(y, dtype=np.float32), sr)
            wavs.append(wav)
        emit('hum', hz=sorted({h for v in hum_by_file.values() for h in v}))

        emit('phase', phase='preset')
        out = os.path.join(tmp, 'preset.json')
        env = dict(os.environ, PYTHONPATH=os.path.join(adir, 'code', 'src'), PYTHONDONTWRITEBYTECODE='1')
        r = subprocess.run([sys.executable, os.path.join(adir, 'code', 'scripts', 'singer_preset.py'),
                            '--ckpt', os.path.join(adir, pin['checkpoint']['path']), '--name', a.name,
                            '--audio', *wavs, '--out', out],
                           cwd=os.path.join(adir, 'code'), env=env, stdout=sys.stderr, stderr=subprocess.PIPE, text=True)
        sys.stderr.write(r.stderr[-4000:])
        if r.returncode != 0 or not os.path.exists(out):
            tail = r.stderr.strip().splitlines()[-1:] or ['']
            if 'voiced' in r.stderr.lower() or 'chunk' in r.stderr.lower():
                fail('no_singing', 5, 'Not enough singing for a voice: it needs at least two 4-second stretches '
                                      'that are mostly sung (about 8 s of singing). ' + tail[0])
            fail('failed', 6, 'Making the voice failed: ' + tail[0])
        try:
            preset = json.load(open(out))
        except (OSError, ValueError) as e:
            fail('failed', 6, f'The voice model wrote an unreadable preset: {e}')
        check_preset(preset)
    preset['made_by'] = dict(atsl_commit=pin['commit'], checkpoint_sha1=pin['checkpoint']['sha1'],
                             recordings=[os.path.basename(p) for p in a.audio], hum_removed_hz=hum_by_file)
    try:
        with open(a.out + '.tmp', 'w') as f:
            json.dump(preset, f, indent=1)
        os.replace(a.out + '.tmp', a.out)
    except OSError as e:
        fail('output', 3, f'Could not write the voice: {e}')
    # first and second half of the singing, where atsl reports them (only shown, never used for sound)
    halves = {k: [round(v['first_half'], 3), round(v['second_half'], 3)] for k, v in preset['fields'].items()
              if v.get('reliability') in ('voice', 'recording')
              and isinstance(v.get('first_half'), (int, float)) and isinstance(v.get('second_half'), (int, float))}
    emit('done', out=a.out, render=preset['render'], chunks=preset.get('n_chunks'), recordings=len(a.audio),
         low=bool((preset.get('n_chunks') or 0) < LOW_CHUNKS), halves=halves,
         seconds=round(time.perf_counter() - t0, 1))


if __name__ == '__main__':
    helper_guard.install()
    try:
        main()
    except Exception as e:                                          # noqa: BLE001  (anything not caught above)
        traceback.print_exc()
        fail('internal', 6, f'Making the voice stopped unexpectedly: {e}')
