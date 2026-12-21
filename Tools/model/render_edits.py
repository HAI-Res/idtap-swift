"""Edit trajectories, get audio back.

audio --(model)--> trajectories --(user edits in IDTAP)--> edited trajectories --(this)--> new audio

The audio is rebuilt with WORLD from the original take. Anything the user did not touch comes out exactly as sung. In an edited trajectory the slow pitch
follows the edited line and the singer's fast motion (vibrato, wobble) rides on top (--mode target);
--mode offset instead shifts the voice by however far the line moved.

Edits that are understood:
  - pitch: any change to a trajectory's pitches or shape (fixed -> glide, glide -> fixed, ...)
  - timing: if the edited track still has the same trajectories in the same order, changed start
    times / durations are applied by time-stretching the voice between trajectory boundaries.
    If trajectories were added, split or deleted, timing is left as sung and only pitch is applied
    (on the absolute time axis).
  - silence: a trajectory turned into silence mutes that stretch.
  Turning silence into a sung note cannot work (there is no voice there to re-pitch); it is reported.

Usage:
  python render_edits.py --audio take.wav --orig piece.json --edited edited.json --out dir [--track 0]
  python render_edits.py --audio take.wav --contours contours.json --out dir      (what the app uses)
  python render_edits.py --orig piece.json --edited edited.json --dump-contours c.json   (reference export)

Contour file (format "render_edits_contours/1"), written by the app so the helper needs no idtap:
  {"format": "render_edits_contours/1", "hop_s": 0.005, "tonic_hz": <raga fundamental>,
   "orig":   {"cents": [...], "trajectories": [{"start_s", "end_s", "id", "pitches_hz": [...]}, ...]},
   "edited": {same}}
  cents[k] = 1200*log2(f/tonic) for frame k (time k*hop_s), null where no trajectory or id 12 (silence).
  Frame filling, per trajectory in track order: i0 = round(start_s/hop), i1 = round(end_s/hop);
  frames i0..i1-1 get the trajectory's pitch at x = (k - i0 + 0.5) / (i1 - i0). Later trajectories overwrite.
  start_s = phrase start + trajectory start (absolute). pitches_hz empty for silence.
  Arrays may be any length; they are padded with null / cut to the audio's frame count.
Needs only numpy, soundfile, pyworld (librosa only if the audio is not 44.1 kHz).
"""
import argparse
import json
import os
import sys

import numpy as np
import soundfile as sf

VERSION = "render_edits 2026-12-20"
SR, FP = 44100, 5.0
HOP = FP / 1000


def track_contour(piece, track):
    """Reference export of one track: cents per 5 ms frame (None = silence) and the trajectory list."""
    tonic = piece.raga.fundamental
    trajs = []
    for ph in piece.phrase_grid[track]:
        for tr in ph.trajectories:
            t0 = ph.start_time + tr.start_time
            trajs.append((t0, t0 + tr.dur_tot, tr))
    n = int(round(trajs[-1][1] / HOP)) if trajs else 0
    c = np.full(n, np.nan)
    for t0, t1, tr in trajs:
        if tr.id == 12:
            continue
        i0, i1 = int(round(t0 / HOP)), min(n, int(round(t1 / HOP)))
        if i1 <= i0:
            continue
        x = (np.arange(i0, i1) - i0 + 0.5) / (i1 - i0)
        c[i0:i1] = [1200 * np.log2(tr.compute(float(v)) / tonic) for v in x]
    return dict(cents=[None if not np.isfinite(v) else round(float(v), 3) for v in c],
                trajectories=[dict(start_s=round(t0, 6), end_s=round(t1, 6), id=tr.id,
                                   pitches_hz=[] if tr.id == 12 else [round(p.frequency, 4) for p in tr.pitches])
                              for t0, t1, tr in trajs]), tonic


def pieces_to_contours(orig, edited, track):
    # the app saves vibrato in the v2 format; the .venv's idtap (0.1.53) can't read it, so use our own newer copy
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'pylib_idtap'))
    from idtap import Piece  # phrase-level durArray overrides trajectory durTot; Piece.from_json applies that
    o, tonic = track_contour(Piece.from_json(json.load(open(orig))), track)
    e, _ = track_contour(Piece.from_json(json.load(open(edited))), track)
    return {'format': 'render_edits_contours/1', 'hop_s': HOP, 'tonic_hz': tonic, 'orig': o, 'edited': e}


def fit(cents, n):
    c = np.array([np.nan if v is None else v for v in cents], dtype=float)[:n]
    return np.concatenate([c, np.full(n - len(c), np.nan)])


def running_median(x, w):
    from numpy.lib.stride_tricks import sliding_window_view
    h = w // 2
    return np.median(sliding_window_view(np.pad(x, h, mode='edge'), w), axis=1)


def time_map(tr_o, tr_e, n_out):
    """For each output frame, the original time it reads from. None if the tracks don't line up."""
    if len(tr_o) != len(tr_e):
        return None
    ko = [0.0] + [t['end_s'] for t in tr_o]
    ke = [0.0] + [t['end_s'] for t in tr_e]
    if np.allclose(ko, ke, atol=0.006):
        return None                                  # no timing edits
    te = np.arange(n_out) * HOP
    return np.interp(te, ke, ko)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--audio')
    ap.add_argument('--orig', help='piece.json as the model wrote it')
    ap.add_argument('--edited', help='the same piece after editing in IDTAP')
    ap.add_argument('--contours', help='contour file written by the app (instead of --orig/--edited)')
    ap.add_argument('--dump-contours', help='write the contour file for --orig/--edited and stop')
    ap.add_argument('--track', type=int, default=0, help='which track holds the trajectories')
    ap.add_argument('--out')
    ap.add_argument('--smooth-ms', type=float, default=20.0, help='cross-fade into and out of edited stretches')
    ap.add_argument('--mode', choices=['target', 'offset'], default='target')
    a = ap.parse_args()
    if a.dump_contours:
        json.dump(pieces_to_contours(a.orig, a.edited, a.track), open(a.dump_contours, 'w'))
        return
    import pyworld as pw
    C = json.load(open(a.contours)) if a.contours else pieces_to_contours(a.orig, a.edited, a.track)
    assert C['format'] == 'render_edits_contours/1' and abs(C['hop_s'] - HOP) < 1e-9, 'unknown contour file'
    os.makedirs(a.out, exist_ok=True)

    y, sr = sf.read(a.audio, always_2d=True)
    y = y.mean(1)
    if sr != SR:
        import librosa
        y = librosa.resample(y, orig_sr=sr, target_sr=SR)
    y = np.ascontiguousarray(y, dtype=np.float64)
    f0, t = pw.harvest(y, SR, f0_floor=65.0, f0_ceil=1000.0, frame_period=FP)
    sp, apd = pw.cheaptrick(y, f0, t, SR), pw.d4c(y, f0, t, SR)
    n = len(f0)

    tonic, tr_o, tr_e = C['tonic_hz'], C['orig']['trajectories'], C['edited']['trajectories']
    c_o = fit(C['orig']['cents'], n)
    n_out = max(n, int(np.ceil(tr_e[-1]['end_s'] / HOP))) if tr_e else n
    n_out = n if abs(n_out - n) < 3 else n_out
    c_e = fit(C['edited']['cents'], n_out)

    # timing: read the original's frames through a time map
    tm = time_map(tr_o, tr_e, n_out)
    if tm is None:
        src = np.minimum(np.arange(n_out), n - 1).astype(float)
        timing = 'unchanged' if len(tr_o) == len(tr_e) else 'kept as sung (trajectories were added/removed)'
    else:
        src = np.clip(tm / HOP, 0, n - 1)
        timing = 'applied'
    i0 = np.floor(src).astype(int)
    i1 = np.minimum(i0 + 1, n - 1)
    w = (src - i0)[:, None]
    sp2 = np.ascontiguousarray((1 - w) * sp[i0] + w * sp[i1])
    ap2 = np.ascontiguousarray((1 - w) * apd[i0] + w * apd[i1])
    near = np.rint(src).astype(int)
    voiced = f0[near] > 0

    # pitch. Untouched stretches: exactly as sung. Edited stretches, two rules:
    #   target (default): "what you draw is what you hear" - the slow pitch follows the edited trajectory and
    #     the singer's fast motion (vibrato, wobble: sung minus its 200 ms median) rides on top. Correcting a
    #     wrong transcription therefore leaves the audio about as sung.
    #   offset: shift the voice by however far the trajectory moved (edited - original); everything the singer
    #     did around the old line is kept, but a corrected transcription moves the audio too.
    sung = np.where(f0 > 0, 1200 * np.log2(np.maximum(f0, 1e-9) / tonic), np.nan)
    sung_r, co_r = sung[near], c_o[near]
    both = np.isfinite(c_e) & np.isfinite(co_r) & np.isfinite(sung_r)
    delta = np.where(both, c_e - co_r, 0.0)
    if a.mode == 'offset':
        want = sung_r + delta
    else:
        filled = np.where(np.isfinite(sung), sung, np.interp(np.arange(n), np.flatnonzero(np.isfinite(sung)),
                                                             sung[np.isfinite(sung)]))
        fast = (filled - running_median(filled, 41))[near]
        want = np.where(both, c_e + fast, sung_r)
    edited = both & (np.abs(c_e - co_r) > 3)                # frames whose trajectory changed (not merely moved)
    mask = edited.astype(float)
    if a.smooth_ms > 0:                                     # cross-fade in and out of edited stretches
        k = max(1, int(a.smooth_ms / FP))
        mask = np.clip(np.convolve(np.pad(mask, k, mode='edge'), np.ones(2 * k + 1) / (2 * k + 1), 'same')[k:-k] * 2, 0, 1)
    new_c = np.where(np.isfinite(sung_r), sung_r + mask * np.nan_to_num(want - sung_r), np.nan)
    new_f0 = np.where(voiced, tonic * 2 ** (new_c / 1200), 0.0)

    # silence edits: model had a note, edit says silence -> mute; the reverse can't be done
    to_silence = np.isfinite(co_r) & ~np.isfinite(c_e) & voiced
    to_sound = ~np.isfinite(co_r) & np.isfinite(c_e) & ~voiced
    out = pw.synthesize(new_f0, sp2, ap2, SR, FP)
    gain = np.where(to_silence, 0.0, 1.0)
    gain = np.convolve(gain, np.ones(4) / 4, 'same')        # 20 ms fades
    out = out[:int(n_out * HOP * SR)]
    out *= np.interp(np.arange(len(out)) / SR, np.arange(n_out) * HOP, gain)
    out = (out / (np.max(np.abs(out)) + 1e-9) * 0.9).astype(np.float32)
    sf.write(f'{a.out}/edited.wav', out, SR, subtype='PCM_16')

    # check: measure the pitch of what came out and compare with what was asked for
    f0c, _ = pw.harvest(out.astype(np.float64), SR, f0_floor=65.0, f0_ceil=1000.0, frame_period=FP)
    m = min(len(f0c), n_out)
    ok = (f0c[:m] > 0) & (new_f0[:m] > 0) & (gain[:m] > 0.99)
    err = np.abs(1200 * np.log2(f0c[:m][ok] / new_f0[:m][ok]))
    edited_frames = mask > 0.5
    e_ed = err[edited_frames[:m][ok]]
    reshaped, moved = None, None
    if len(tr_o) == len(tr_e):
        pk = lambda z: (z['id'], [round(f, 2) for f in z['pitches_hz']])  # noqa: E731
        reshaped = [i for i, (x, z) in enumerate(zip(tr_o, tr_e)) if pk(x) != pk(z)]
        moved = [i for i, (x, z) in enumerate(zip(tr_o, tr_e))
                 if abs(x['start_s'] - z['start_s']) > 0.006 or abs(x['end_s'] - z['end_s']) > 0.006]
    rep = dict(version=VERSION, mode=a.mode, timing=timing, trajectories_orig=len(tr_o), trajectories_edited=len(tr_e),
               reshaped_trajectories=reshaped,
               retimed_trajectories=(f'{len(moved)} (first {moved[0]})' if moved else moved),
               frames_repitched=int(edited_frames.sum()), frames_muted=int((gain < 0.01).sum()),
               frames_silence_to_note_unrenderable=int(to_sound.sum()),
               output_pitch_error_c=dict(all_median=round(float(np.median(err)), 1),
                                         edited_median=round(float(np.median(e_ed)), 1) if len(e_ed) else None,
                                         edited_p90=round(float(np.percentile(e_ed, 90)), 1) if len(e_ed) else None),
               duration_s=dict(orig=round(n * HOP, 2), edited=round(n_out * HOP, 2)))
    json.dump(rep, open(f'{a.out}/report.json', 'w'), indent=1)
    np.savez_compressed(f'{a.out}/contours.npz', sung=sung, c_orig=c_o, c_edit=c_e, new_c=new_c, mask=mask,
                        f0_out=f0c, src=src, tonic=tonic)
    print(json.dumps(rep, indent=1))
    if to_sound.sum() > 20:
        print('note: some edits put a note where nothing was sung; those stretches stay silent')


if __name__ == '__main__':
    main()
