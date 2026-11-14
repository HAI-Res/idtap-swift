"""List or export the training pairs the IDTAP app keeps: for every model transcription, the
audio, the model's original output (frozen when the model ran) and Raymond's latest saved edit.

The app writes Local Transcriptions/Model Outputs/<run id>/{model_output.json, decoded.json,
provenance.json} and an index.jsonl line per run (Apps/IDTAP/Document/ModelOutputStore.swift).

A run is either a whole transcription file (Transcribe Recording…) or one track of a file
(Transcribe into New Track…, #17; provenance "track", plus imported_track.json = the track as
added). Two kinds of pair come out of a run:
- edit: the model's track as Raymond last saved it, against the model's output;
- independent: the file's other tracks that have sung notes and didn't come from the model
  (hand transcriptions of the same recording), against the model's output.

    python3 model_pairs.py list                       # every run: edited yet? audio found?
    python3 model_pairs.py export --out DIR [--all]   # one folder per pair + pairs.jsonl
                                                      # (edited ones only, unless --all)

The library is ~/Library/Application Support/studio.swara.idtap/Local Transcriptions, or
$IDTAP_LOCAL_LIBRARY_DIR, or --library. Audio of swara.studio recordings comes from the app's
media cache. Each provenance carries the audio sha1 and swara.studio id, to keep these recordings
out of eval sets.
"""
import argparse
import hashlib
import json
import os
import shutil
import sys

CACHE = os.path.expanduser('~/Library/Caches/studio.swara.idtap/media')


def library(arg):
    return os.path.abspath(os.path.expanduser(arg or os.environ.get('IDTAP_LOCAL_LIBRARY_DIR')
                                              or '~/Library/Application Support/studio.swara.idtap/Local Transcriptions'))


def sha1(path):
    h = hashlib.sha1()
    with open(path, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def sung(track):
    """Has the track any trajectory other than silence (id 12)?"""
    for ph in track or []:
        for row in ph.get('trajectoryGrid') or [ph.get('trajectories') or []]:
            if any((t or {}).get('id') != 12 for t in row or []):
                return True
    return False


def runs(lib):
    """(run folder, provenance, edited piece path or None, audio path or None, status) per run, oldest first."""
    out_dir = os.path.join(lib, 'Model Outputs')
    if not os.path.isdir(out_dir):
        return []
    rec_index = {}
    p = os.path.join(lib, '.recordings.json')
    if os.path.exists(p):
        rec_index = json.load(open(p))
    # The app maps each transcription file to the run it came from, and drops the entry when
    # the file is trashed; a file name reused later by an unrelated transcription is then not
    # this run's edited half.
    run_of = {}
    p = os.path.join(lib, '.model_outputs.json')
    if os.path.exists(p):
        run_of = json.load(open(p))
    model_tracks = {}   # file -> tracks that came from the model
    for k in run_of:
        f, _, t = k.partition('#')
        model_tracks.setdefault(f, set()).add(int(t) if t else 0)
    rows = []
    for rid in sorted(os.listdir(out_dir)):
        d = os.path.join(out_dir, rid)
        pp = os.path.join(d, 'provenance.json')
        if not os.path.isfile(pp):
            continue
        prov = json.load(open(pp))
        tf, track = prov.get('transcription_file'), prov.get('track')
        key = tf if track is None else f'{tf}#{track}'
        piece = os.path.join(lib, tf) if tf else None
        piece = piece if piece and os.path.exists(piece) and run_of.get(key) == prov['run_id'] else None
        grid = None
        if piece is not None:
            try:
                grid = json.load(open(piece)).get('phraseGrid') or []
            except (OSError, ValueError):
                grid = None
        mtrack = track or 0
        hand = [i for i, tr in enumerate(grid or []) if i != mtrack and i not in model_tracks.get(tf, set()) and sung(tr)]
        prov['_hand_tracks'] = hand
        audio = None
        a = prov.get('audio', {})
        if piece is not None and prov['transcription_file'] in rec_index:
            cand = os.path.join(lib, 'Recordings', rec_index[prov['transcription_file']])
            audio = cand if os.path.exists(cand) else None
        if audio is None and a.get('audio_id'):
            cand = os.path.join(CACHE, a['audio_id'], 'audio.opus')
            audio = cand if os.path.exists(cand) else None
        if audio is None and a.get('path_at_transcription') and os.path.exists(a['path_at_transcription']):
            audio = a['path_at_transcription']
        if not tf:
            status = 'on swara.studio (not exported yet)'
        elif piece is None:
            status = 'transcription deleted'
        elif track is not None:
            imp = os.path.join(d, 'imported_track.json')
            if grid is None or track >= len(grid):
                status = 'track not saved yet' if grid is not None else 'transcription unreadable'
            elif not os.path.exists(imp):
                status = 'unknown (no imported track)'
            else:
                status = 'not edited yet' if grid[track] == json.load(open(imp)) else 'edited'
        elif not prov.get('transcription_sha1_at_import'):
            status = 'unknown (no import hash)'   # can't tell edited from not; never exported as a pair
        elif sha1(piece) == prov.get('transcription_sha1_at_import'):
            status = 'not edited yet'
        else:
            status = 'edited'
        if audio and a.get('sha1') and audio.endswith(('.wav', '.m4a', '.flac', '.mp3', '.aiff')) and sha1(audio) != a['sha1']:
            status += ', audio changed since'
        if hand and piece is not None:
            status += f', hand track{"s" if len(hand) > 1 else ""} {", ".join(str(i + 1) for i in hand)}'
        rows.append((d, prov, piece, audio, status))
    return rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('command', choices=('list', 'export'))
    ap.add_argument('--library')
    ap.add_argument('--out')
    ap.add_argument('--all', action='store_true', help='export: also runs not edited yet')
    a = ap.parse_args()
    rows = runs(library(a.library))
    if a.command == 'list':
        if not rows:
            print('no model runs kept yet')
        for d, prov, piece, audio, status in rows:
            where = prov.get('transcription_file') or prov.get('transcription_id')
            if prov.get('track') is not None:
                where = f'{where} track {prov["track"] + 1}'
            print(f'{prov["run_id"]}  {status:34s} {prov["model"]}  {where}'
                  f'  audio: {os.path.basename(audio) if audio else "MISSING"}')
        n = sum(1 for r in rows if r[4].startswith('edited'))
        h = sum(1 for r in rows if r[2] is not None and r[1]['_hand_tracks'])
        print(f'{len(rows)} runs, {n} edited (edit pairs), {h} with a hand track (independent pairs)')
        return 0
    if not a.out:
        sys.exit('export needs --out DIR')
    os.makedirs(a.out, exist_ok=True)
    lines = 0
    with open(os.path.join(a.out, 'pairs.jsonl'), 'w') as index:
        for d, prov, piece, audio, status in rows:
            kinds = (['edit'] if status.startswith('edited') else []) + (['independent'] if prov['_hand_tracks'] else [])
            if piece is None or audio is None or status.startswith('unknown') or not (a.all or kinds):
                continue
            dst = os.path.join(a.out, prov['run_id'])
            os.makedirs(dst, exist_ok=True)
            for f in ('model_output.json', 'decoded.json', 'provenance.json', 'imported_track.json'):
                if os.path.exists(os.path.join(d, f)):
                    shutil.copyfile(os.path.join(d, f), os.path.join(dst, f))
            shutil.copyfile(piece, os.path.join(dst, 'edited.json'))
            ext = os.path.splitext(audio)[1] or '.audio'
            shutil.copyfile(audio, os.path.join(dst, 'audio' + ext))
            index.write(json.dumps(dict(run_id=prov['run_id'], status=status, kinds=kinds, dir=prov['run_id'], audio='audio' + ext,
                                        model_track=prov.get('track') or 0, hand_tracks=prov['_hand_tracks'],
                                        audio_sha1=prov.get('audio', {}).get('sha1'), audio_id=prov.get('audio', {}).get('audio_id'),
                                        model=prov['model'], weights_sha1=prov['weights_sha1'], tree_sha1=prov['tree_sha1'],
                                        settings=prov['settings'], tonic_hz=prov.get('tonic_hz'))) + '\n')
            lines += 1
    print(f'exported {lines} pair(s) to {a.out}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
