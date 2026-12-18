"""Transcribe a vocal recording (solo voice or a vocal stem) with the pinned student on this Mac and write IDTAP
Piece JSON. The app runs this with <model home>/student/.venv/bin/python (docs/model-integration.md). Events and
exit codes are idtap_transcribe.py's: one JSON object per line on stdout; 0 ok, 2 bad arguments, 3 environment,
4 stale pin, 5 audio, 6 processing failed.

    python idtap_student.py --audio take.wav --out take.json --voice M --title "Take 2" --tonic 146.8
"""
import argparse
import json
import os
import sys
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import student_pin  # noqa: E402
import helper_guard  # noqa: E402

EVENTS = sys.stdout
sys.stdout = sys.stderr       # library prints go to the log, not the event stream


def emit(event, **kw):
    EVENTS.write(json.dumps(dict(event=event, **kw)) + '\n')
    EVENTS.flush()


def fail(code, exit_code, message):
    emit('error', code=code, message=message)
    sys.exit(exit_code)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--audio', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--voice', choices=('M', 'F'), required=True)
    ap.add_argument('--title', required=True)
    ap.add_argument('--tonic', type=float, required=True, help='Sa in Hz (the student cannot estimate it yet)')
    ap.add_argument('--lam', type=float, default=0.05, help='density: larger writes fewer dots')
    ap.add_argument('--raga', help='raga name for the piece')
    ap.add_argument('--language', help='hin, yue-jyutping or kmr-script_latin: the syllables are written in its phoneme pack, and for hin, yue and kmr the words come from a recogniser (lyrics.py)')
    ap.add_argument('--no-lyrics', action='store_true', help="keep the student's own syllable text")
    ap.add_argument('--home')
    ap.add_argument('--allow-stale-pin', action='store_true')
    a = ap.parse_args()
    helper_guard.install()
    t0 = time.time()
    home = student_pin.home_dir(a.home)
    problems = student_pin.verify(home)
    if problems and not a.allow_stale_pin:
        missing = not os.path.exists(os.path.join(home, 'STUDENT_PINNED.json'))
        fail('environment' if missing else 'stale_pin', 3 if missing else 4,
             ("The syllable proposer-refiner model isn't set up on this Mac." if missing else 'The syllable proposer-refiner model on this Mac differs from its pin: ' + '; '.join(problems[:3]) + '.')
             + (' Choose File > Set Up Models… in IDTAP to install it.' if missing else ' Choose File > Set Up Models… in IDTAP and reinstall it.'))
    pin = student_pin.read_pin(home) or {}
    if not os.path.exists(a.audio):
        fail('audio', 5, f'No recording at {a.audio}')
    emit('start', model='student', pin=str(pin.get('commit', ''))[:12])
    emit('phase', phase='load')
    try:
        import soundfile as sf
        wav = a.audio
        try:
            dur = sf.info(wav).duration
        except Exception:                                        # noqa: BLE001  (m4a and the like: macOS decodes it)
            import subprocess
            import tempfile
            wav = os.path.join(tempfile.mkdtemp(prefix='idtap-student-'), 'decoded.wav')
            r = subprocess.run(['/usr/bin/afconvert', '-f', 'WAVE', '-d', 'LEF32', a.audio, wav], capture_output=True, text=True)
            if r.returncode != 0:
                fail('audio', 5, 'Not a recording macOS can decode.')
            dur = sf.info(wav).duration
        emit('tonic', hz=a.tonic, estimated=False)
        os.environ['ATSL_SRC'] = os.path.join(home, 'src')
        import student_engine

        def progress(ph, done=None, total=None):
            if ph == 'windows' and done == 1:
                emit('phrases', total=total)
            if ph == 'lyrics' and done == 0:
                emit('phase', phase='lyrics')
            if done is not None:
                emit('progress', done=done, total=total)
        emit('phase', phase='decode')
        piece, rep = student_engine.transcribe(wav, a.tonic, a.title, os.path.join(home, 'ckpt', 'amortized.pt'),
                                               thresholds=os.path.join(home, 'ckpt', 'thresholds.json'), lam=a.lam,
                                               female=a.voice == 'F', duration=dur, progress=progress,
                                               raga=a.raga, language=a.language, lyrics=not a.no_lyrics)
    except SystemExit:
        raise
    except Exception as e:                                       # noqa: BLE001
        traceback.print_exc()
        fail('failed', 6, f'The syllable proposer-refiner model stopped: {type(e).__name__}: {e}')
    if not rep.get('trajectories'):
        fail('audio', 5, 'No singing found in the recording.')
    try:
        tmp = a.out + '.tmp'
        with open(tmp, 'w') as f:
            json.dump(piece, f, default=str)
        os.replace(tmp, a.out)
    except OSError as e:
        fail('environment', 3, f'Could not write {a.out}: {e}')
    emit('done', out=a.out, trajectories=rep['trajectories'], syllables=rep['syllables'], tonic_hz=a.tonic,
         seconds=round(time.time() - t0, 1), phrase_divisions=[],
         lyrics=rep.get('lyrics'), syllables_with_text=rep.get('syllables_with_text', 0),
         provenance={'model': student_pin.MODEL, 'commit': pin.get('commit'), 'checkpoint_sha1': student_pin.CKPT_SHA1, 'lam': a.lam})


if __name__ == '__main__':
    main()
