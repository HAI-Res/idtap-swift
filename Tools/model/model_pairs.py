"""List or export the training pairs the IDTAP app keeps: for every model transcription, the
audio, the model's original output (frozen when the model ran) and Raymond's latest saved edit.

The app writes Local Transcriptions/Model Outputs/<run id>/{model_output.json, decoded.json,
provenance.json} and an index.jsonl line per run (Apps/IDTAP/Document/ModelOutputStore.swift).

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
    rows = []
    for rid in sorted(os.listdir(out_dir)):
        d = os.path.join(out_dir, rid)
        pp = os.path.join(d, 'provenance.json')
        if not os.path.isfile(pp):
            continue
        prov = json.load(open(pp))
        piece = os.path.join(lib, prov['transcription_file'])
        piece = piece if os.path.exists(piece) and run_of.get(prov['transcription_file']) == prov['run_id'] else None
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
        if piece is None:
            status = 'transcription deleted'
        elif not prov.get('transcription_sha1_at_import'):
            status = 'unknown (no import hash)'   # can't tell edited from not; never exported as a pair
        elif sha1(piece) == prov.get('transcription_sha1_at_import'):
            status = 'not edited yet'
        else:
            status = 'edited'
        if audio and a.get('sha1') and audio.endswith(('.wav', '.m4a', '.flac', '.mp3', '.aiff')) and sha1(audio) != a['sha1']:
            status += ', audio changed since'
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
            print(f'{prov["run_id"]}  {status:24s} {prov["model"]}  {prov["transcription_file"]}'
                  f'  audio: {os.path.basename(audio) if audio else "MISSING"}')
        n = sum(1 for r in rows if r[4].startswith('edited'))
        print(f'{len(rows)} runs, {n} edited (pairs)')
        return 0
    if not a.out:
        sys.exit('export needs --out DIR')
    os.makedirs(a.out, exist_ok=True)
    lines = 0
    with open(os.path.join(a.out, 'pairs.jsonl'), 'w') as index:
        for d, prov, piece, audio, status in rows:
            if piece is None or audio is None or status.startswith('unknown') or not (a.all or status.startswith('edited')):
                continue
            dst = os.path.join(a.out, prov['run_id'])
            os.makedirs(dst, exist_ok=True)
            for f in ('model_output.json', 'decoded.json', 'provenance.json'):
                if os.path.exists(os.path.join(d, f)):
                    shutil.copyfile(os.path.join(d, f), os.path.join(dst, f))
            shutil.copyfile(piece, os.path.join(dst, 'edited.json'))
            ext = os.path.splitext(audio)[1] or '.audio'
            shutil.copyfile(audio, os.path.join(dst, 'audio' + ext))
            index.write(json.dumps(dict(run_id=prov['run_id'], status=status, dir=prov['run_id'], audio='audio' + ext,
                                        audio_sha1=prov.get('audio', {}).get('sha1'), audio_id=prov.get('audio', {}).get('audio_id'),
                                        model=prov['model'], weights_sha1=prov['weights_sha1'], tree_sha1=prov['tree_sha1'],
                                        settings=prov['settings'], tonic_hz=prov.get('tonic_hz'))) + '\n')
            lines += 1
    print(f'exported {lines} pair(s) to {a.out}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
