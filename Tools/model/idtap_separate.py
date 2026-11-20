"""Separate the voice from an accompanied recording on this Mac: a denoise pass, then BS-Roformer ep 317
(separate_engine.py, a copy of HAI-Res/idtap-transcribe idtap_transcribe/separate.py). Run with
<model home>/separate/.venv/bin/python. Events on stdout as the other helpers: phase (denoise, separate),
progress, error; then `separated` with the stem's path.

    python idtap_separate.py --audio mix.wav --work DIR [--home ~/idtap-model]
"""
import argparse
import json
import os
import sys
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import separate_pin  # noqa: E402

EVENTS = sys.stdout
sys.stdout = sys.stderr


def emit(event, **kw):
    EVENTS.write(json.dumps(dict(event=event, **kw)) + '\n')
    EVENTS.flush()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--audio', required=True)
    ap.add_argument('--work', required=True)
    ap.add_argument('--home')
    a = ap.parse_args()
    home = separate_pin.home_dir(a.home)
    problems = separate_pin.verify(home)
    if problems:
        emit('error', code='environment', message="Voice separation isn't set up on this Mac. Run: python3 '"
             + os.path.join(HERE, 'separate_pin.py') + "' setup")
        sys.exit(3)
    if not os.path.exists(a.audio):
        emit('error', code='audio', message=f'No recording at {a.audio}')
        sys.exit(5)
    os.environ['PATH'] = os.pathsep.join([os.environ.get('PATH', ''), '/opt/homebrew/bin', '/usr/local/bin', os.path.expanduser('~/bin')])
    t0 = time.time()
    try:
        import shutil
        if not shutil.which('ffmpeg'):
            emit('error', code='environment', message='Voice separation needs ffmpeg (brew install ffmpeg).')
            sys.exit(3)
        import separate_engine
        chain = separate_engine.Chain(os.path.join(home, 'models'))
        stem = chain.run(a.audio, a.work, progress=lambda ph, **k: emit('progress', **k) if ph == 'steps' else emit('phase', phase=ph))
    except SystemExit:
        raise
    except Exception as e:                                       # noqa: BLE001
        traceback.print_exc()
        emit('error', code='failed', message=f'Voice separation stopped: {type(e).__name__}: {e}')
        sys.exit(6)
    emit('separated', stem=str(stem), seconds=round(time.time() - t0, 1))


if __name__ == '__main__':
    main()
