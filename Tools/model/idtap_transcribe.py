"""Transcribe a vocal recording with the pinned trajectory model and write IDTAP Piece JSON.

The IDTAP app runs this with <model home>/.venv/bin/python (docs/model-integration.md). It
only calls the model repo's own functions from the pinned copy in <home>/tree:
transcribe_stem.phrases / decode_phrase for cutting and decoding, and sing_to_idtap.estimate_sa /
build_piece for Sa and the Piece. stdout carries one JSON event per line; everything else
goes to stderr.

    python idtap_transcribe.py --audio take.wav --out take.json --voice M --title "Take 2" \
        --raga Yaman --rerank 4 --cutter voicing --overlap 0.5 --octave-margin 1.25 --hum-filter auto

Exit codes: 0 ok, 2 bad arguments, 3 environment (incl. the output can't be written), 4 stale pin,
5 audio/no singing, 6 processing failed (hum check, Sa, cutting, decoding, or anything unexpected).
Every failure sends an `error` event first.
"""
import argparse
import json
import os
import sys
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import model_pin  # noqa: E402
import hum_filter  # noqa: E402
import audio_io  # noqa: E402
import helper_guard  # noqa: E402

EVENTS = sys.stdout
sys.stdout = sys.stderr       # library prints go to the log, not the event stream


# A pause between two cut phrases at least this long (s, between the padded spans) starts a new
# IDTAP phrase. The cutter's own splits of a long phrase leave no gap; a real pause (an unvoiced
# run of 0.2 s or more) leaves at least 0.04 s once both spans are padded by 0.08 s.
PHRASE_GAP_S = 0.02


def clip_to_span(segs, span):
    """decode_phrase keeps the segment crossing the phrase end whole and leaves clipping at the end
    to the caller (its docstring). sing_to_idtap.build_piece clips only at the next phrase's start,
    so the last note ran on through the pause and the pause was lost. Clip here: durations cut at
    `span`, then a 10 ms silence at the last pitch."""
    out, t = [], 0.0
    for seg in segs:
        room = span - t
        if room <= 1e-3:
            break
        d = min(seg['duration_s'], room)
        out.append(dict(seg, duration_s=d))
        t += d
    if out and out[-1]['type'] != 'silence':
        out.append(dict(type='silence', pitch_steps=out[-1]['pitch_steps'], duration_s=0.01, slope=None))
    return out


def emit(event, **kw):
    EVENTS.write(json.dumps(dict(event=event, **kw)) + '\n')
    EVENTS.flush()


def fail(code, exit_code, message):
    emit('error', code=code, message=message)
    sys.exit(exit_code)


class Args(argparse.ArgumentParser):
    def error(self, message):                                       # bad arguments: an error event, exit 2
        fail('arguments', 2, f'Bad arguments: {message}')


def main():
    ap = Args(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--audio', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--voice', choices=('M', 'F'), required=True)
    ap.add_argument('--title', required=True)
    ap.add_argument('--raga', required=True, help='raga name for the piece (names the pitch grid)')
    ap.add_argument('--singer', default='')
    ap.add_argument('--tonic', type=float, help='Sa in Hz; estimated from the singing when omitted')
    # the decoding settings: required, so the caller states them (they must match PINNED.json)
    ap.add_argument('--rerank', type=int, required=True)
    ap.add_argument('--cutter', choices=('voicing', 'rms'), required=True)
    ap.add_argument('--overlap', type=float, required=True)
    ap.add_argument('--octave-margin', type=float, required=True)
    ap.add_argument('--hum-filter', choices=('auto', 'off'), required=True,
                    help='auto: find steady hum in the pauses and notch it out before transcribing (hum_filter.py)')
    ap.add_argument('--device', default='cpu')
    ap.add_argument('--home')
    ap.add_argument('--decoded-out', help="also write the model's own output (tokens per phrase, before the piece is built) here")
    ap.add_argument('--allow-stale-pin', action='store_true', help='run even if the code differs from its pin (warns)')
    a = ap.parse_args()
    t_start = time.perf_counter()

    home = model_pin.home_dir(a.home)
    try:
        pin = model_pin.read_pin(home)
        built = json.load(open(model_pin.REPO_PIN)) if os.path.exists(model_pin.REPO_PIN) else None
    except (OSError, ValueError) as e:
        fail('not_set_up', 3, f'A PINNED.json could not be read ({e}). Choose File > Set Up Models… in IDTAP and reinstall the Hindustani LM-RL model.')
    if pin is None:
        fail('not_set_up', 3, f'The transcription model is not set up in {home} (no PINNED.json). '
                              'Choose File > Set Up Models… in IDTAP to install it.')
    problems = model_pin.verify(home)
    if problems:
        missing = [p for p in problems if p.startswith(('no ', 'missing'))]
        if missing:
            fail('not_set_up', 3, 'The model copy is incomplete: ' + '; '.join(missing))
        if not a.allow_stale_pin:
            fail('stale_pin', 4, 'The model code in ' + home + ' no longer matches its pin: ' + '; '.join(problems)
                 + '. Check with model_pin.py verify, re-pin with model_pin.py update.')
        emit('warning', message='running with a stale pin: ' + '; '.join(problems))
    # Everyone runs the snapshot this app was built with (Tools/model/PINNED.json, shipped next to this file).
    if built is not None:
        if model_pin.snapshot_id(built) != model_pin.snapshot_id(pin):
            msg = (f'This Mac has model {model_pin.snapshot_id(pin)}, but this copy of IDTAP was built for '
                   f'{model_pin.snapshot_id(built)}. Choose File > Set Up Models… in IDTAP and reinstall the trajectory model'
                   + '. (After model_pin.py update, publish the new model with model_pin.py snapshot.)')
            if not a.allow_stale_pin:
                fail('stale_pin', 4, msg)
            emit('warning', message=msg)
    want = pin['settings']
    asked = dict(rerank=a.rerank, cutter=a.cutter, overlap_s=a.overlap, octave_margin=a.octave_margin, hum_filter=a.hum_filter)
    differ = [f'{k} {asked[k]!r} (pin {want.get(k)!r})' for k in asked if asked[k] != want.get(k)]
    if differ:
        fail('settings', 2, 'Decoding settings differ from PINNED.json: ' + ', '.join(differ))
    if a.voice not in ('M', 'F'):
        fail('settings', 2, 'voice must be M or F')

    cache = os.path.join(home, '.cache')
    os.environ.setdefault('NUMBA_CACHE_DIR', os.path.join(cache, 'numba'))
    os.environ.setdefault('MPLCONFIGDIR', os.path.join(cache, 'matplotlib'))
    sys.path.insert(0, os.path.join(home, 'tree'))
    try:
        import librosa
        import torch
        from idtap.enums import Instrument
        from training.trajectory_transformer import features as F
        from training.trajectory_transformer import transcribe_stem as TS
        from training.trajectory_transformer.model import TrajectoryTransformer
        from sing_to_idtap import build_piece, estimate_sa
    except Exception as e:                                          # noqa: BLE001
        traceback.print_exc()
        fail('import', 3, f'Could not load the model code: {e}')
    if float(TS.V_GATE_DB) != float(want['voicing_gate_db']):
        fail('stale_pin', 4, f'voicing gate is {TS.V_GATE_DB} dB in the code, {want["voicing_gate_db"]} in the pin')
    if a.rerank > 0:   # decode_phrase reads the sampling temperature and batching from the code; they must match the pin
        code = dict(rerank_temp=float(getattr(TS, 'RERANK_TEMP', -1)), rerank_batch=bool(getattr(TS, 'RERANK_BATCH', False)))
        off = [f'{k} {code[k]!r} in the code, {want.get(k)!r} in the pin' for k in code
               if k in want and code[k] != (float(want[k]) if k == 'rerank_temp' else bool(want[k]))]
        if off:
            fail('stale_pin', 4, 'Rerank settings differ: ' + '; '.join(off))
    if a.device == 'mps' and not torch.backends.mps.is_available():   # the Mac's GPU; same notes on CPU, only slower
        emit('warning', message="This Mac's GPU isn't available to the model; transcribing on the CPU (slower).")
        a.device = 'cpu'

    emit('phase', phase='load')
    try:
        y, _ = audio_io.load(a.audio, F.SR, librosa)
    except Exception as e:                                          # noqa: BLE001
        fail('audio', 5, f'Could not read the recording: {e}')
    dur = len(y) / F.SR
    emit('start', audio_s=round(dur, 2), model=pin['model'], pin=pin['tree_sha1'][:12], device=a.device)
    if dur < 0.5:
        fail('audio', 5, 'The recording is too short to transcribe.')

    hum = []
    if a.hum_filter == 'auto':
        emit('phase', phase='hum')
        try:
            hum = hum_filter.detect(y, F.SR)
            if hum:
                filtered = hum_filter.remove(y, F.SR, hum)
                emit('hum', hz=[round(h, 1) for h in hum], removed_dbfs=round(hum_filter.removed_dbfs(y, filtered), 1))
                y = filtered
            else:
                emit('hum', hz=[], removed_dbfs=None)
        except Exception as e:                                      # noqa: BLE001
            traceback.print_exc()
            fail('hum', 6, f'The hum check failed: {e}')

    if a.tonic:
        tonic, estimated = float(a.tonic), False
    else:
        emit('phase', phase='tonic')
        try:
            tonic, estimated = estimate_sa(y, F.SR), True
        except SystemExit:
            fail('no_singing', 5, "Couldn't find enough singing to estimate Sa. Type Sa and try again.")
        except Exception as e:                                      # noqa: BLE001
            traceback.print_exc()
            fail('tonic', 6, f'Estimating Sa failed: {e}. Type Sa and try again.')
    emit('tonic', hz=round(tonic, 2), estimated=estimated)

    emit('phase', phase='cut')
    try:
        spans = TS.phrases(y, F.SR, a.cutter)
    except Exception as e:                                          # noqa: BLE001
        traceback.print_exc()
        fail('cut', 6, f'Cutting the recording into phrases failed: {e}')
    if not spans:
        fail('no_singing', 5, 'No sung phrases were found in the recording.')
    emit('phrases', total=len(spans))

    emit('phase', phase='decode')
    try:
        ck = torch.load(os.path.join(home, pin['weights']['path']), map_location=a.device, weights_only=False)
        model = TrajectoryTransformer(freq_bins=145).to(a.device)
        model.load_state_dict(ck['model_state_dict'])
        model.eval()
        del ck
        phr, raw = [], []
        for i, (s0, s1) in enumerate(spans):
            segs, _ = TS.decode_phrase(model, y, F.SR, s0, s1, tonic, a.device, a.octave_margin, a.overlap, a.rerank)
            raw.append(dict(start_s=round(s0, 3), end_s=round(s1, 3), segments=segs))
            phr.append(dict(start_s=round(s0, 3), end_s=round(s1, 3), segments=clip_to_span(segs, s1 - s0)))
            emit('progress', done=i + 1, total=len(spans))
        inst = Instrument('Vocal (M)' if a.voice == 'M' else 'Vocal (F)')
        js, n_sung = build_piece(phr, tonic, dur, inst, a.title, None, False, a.singer, a.raga)
    except Exception as e:                                          # noqa: BLE001
        traceback.print_exc()
        fail('decode', 6, f'Transcription failed: {e}')

    try:
        tmp = a.out + '.tmp'
        with open(tmp, 'w') as f:
            json.dump(js, f, default=str)
        os.replace(tmp, a.out)
        audio_sha1 = model_pin.sha1_file(a.audio)
        if a.decoded_out:
            # The model's output as decode_phrase returns it (the segment crossing each phrase end kept
            # whole), before clip_to_span and build_piece: what a fine-tune on edited pieces trains on.
            with open(a.decoded_out + '.tmp', 'w') as f:
                json.dump(dict(tonic_hz=tonic, tonic_estimated=estimated, dur_s=dur, audio_sha1=audio_sha1,
                               model=pin['model'], weights_sha1=pin['weights']['sha1'], tree_sha1=pin['tree_sha1'],
                               settings=want, hum_hz=[round(h, 1) for h in hum], phrases=raw), f)
            os.replace(a.decoded_out + '.tmp', a.decoded_out)
    except OSError as e:
        fail('output', 3, f'Could not write the transcription: {e}')
    # where the app divides the one phrase build_piece makes: in the middle of each pause, so every
    # phrase starts and ends with silence (a sung dot ON a division is locked in the editor,
    # Piece.constrainDragDotTime, as on the web)
    divisions = [round((prev['end_s'] + p['start_s']) / 2, 3) for prev, p in zip(phr, phr[1:])
                 if p['start_s'] - prev['end_s'] >= PHRASE_GAP_S]
    emit('done', out=a.out, phrases=len(spans), trajectories=n_sung, tonic_hz=round(tonic, 2), phrase_divisions=divisions,
         seconds=round(time.perf_counter() - t_start, 1),
         provenance=dict(model=pin['model'], tree_sha1=pin['tree_sha1'], weights_sha1=pin['weights']['sha1'],
                         copied_at=pin['copied_at'], settings=want, tonic_estimated=estimated,
                         hum_hz=[round(h, 1) for h in hum], audio_sha1=audio_sha1,
                         audio_bytes=os.path.getsize(a.audio), audio_name=os.path.basename(a.audio), audio_s=round(dur, 3)))


if __name__ == '__main__':
    helper_guard.install()
    try:
        main()
    except Exception as e:                                          # noqa: BLE001  (anything not caught above)
        traceback.print_exc()
        fail('internal', 6, f'Transcription stopped unexpectedly: {e}')
