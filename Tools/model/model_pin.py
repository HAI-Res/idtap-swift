"""The pinned copy of the trajectory-model code and weights that the IDTAP app transcribes with.

The app never runs the cluster code directly. It runs a copy in <home>/tree plus
<home>/weights, and <home>/PINNED.json records where the copy came from, its sha1s and the
decoding settings the app uses. Updating the copy is a deliberate step that shows the diff
first.

Everyone in the lab runs the same model: the repo's Tools/model/PINNED.json names a frozen
snapshot on the cluster (SNAPSHOT_ROOT/<id>/), and `fetch` installs exactly that snapshot.

    python model_pin.py fetch             # install the repo pin's snapshot into <home> (setup.sh runs this)
    python model_pin.py verify            # does <home> still match PINNED.json?

Changing the model (Raymond):

    python model_pin.py update            # copy the live cluster code, show what changed, ask, re-pin <home>
    python model_pin.py settings          # set the pin's decoding settings to SETTINGS (shows the change, asks)
    python model_pin.py snapshot          # freeze <home> as a new snapshot on the cluster; write the repo pin

<home> is ~/idtap-model, or $IDTAP_MODEL_HOME, or --home. The cluster is reached as
slurm-login.csail.mit.edu with ssh keys; set IDTAP_SLURM_USER if your CSAIL username differs
from the one your ssh config gives that address (IDTAP_SLURM_HOST overrides the address).
Only `snapshot` writes to the cluster, and it never changes an existing snapshot.
"""
import argparse
import difflib
import hashlib
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone

HOST = os.environ.get('IDTAP_SLURM_HOST') or 'slurm-login.csail.mit.edu'
if os.environ.get('IDTAP_SLURM_USER'):
    HOST = f"{os.environ['IDTAP_SLURM_USER']}@{HOST}"
CLUSTER_ROOT = '/data/hai-res/shared/raymond8/traj_v2'
# Frozen snapshots for the app, one folder per pin, never changed once written: <id>/{tree,weights,PINNED.json}
SNAPSHOT_ROOT = '/data/hai-res/shared/idtap-model'
# The pin the app ships with (this folder is copied into the app as Resources/model).
REPO_PIN = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'PINNED.json')
SSH = ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20']
# (cluster path under CLUSTER_ROOT, path under <home>/tree): only the .py files directly in each folder
CODE_DIRS = [('training/trajectory_transformer', 'training/trajectory_transformer'),
             ('dataset/synthetic', 'dataset/synthetic')]
CODE_FILES = [('dataset/__init__.py', 'dataset/__init__.py'), ('sing_to_idtap.py', 'sing_to_idtap.py')]
WEIGHTS = ('export/rg_world_tx_weights.pt', 'rg_world_tx_weights.pt')
MODEL = 'rg_world_tx'
# The decoding the app uses. Keep in step with TranscriptionSettings.pinned in the app.
# rerank 4 (2026-12-04, Raymond): greedy + 4 samples at T 0.6, decoded as one batch, the best fit to the
# phrase's harmonics kept. rerank_temp and rerank_batch are transcribe_stem.RERANK_TEMP / RERANK_BATCH,
# recorded here; the helper checks the pinned code still has them. device mps (the Mac's GPU): koyaliya_60s
# 61 s vs ~140 s on CPU, same notes in all 25 phrases (sampling uses CPU random streams); the helper falls
# back to CPU if the GPU isn't available.
SETTINGS = dict(decoding='rerank', rerank=4, rerank_temp=0.6, rerank_batch=True, cutter='voicing', voicing_gate_db=50.0, overlap_s=0.5,
                octave_margin=1.25, octave_min_s=0.1, octave_skip_types=['cosine'], device='mps',
                hum_filter='auto')


def home_dir(arg=None):
    return os.path.abspath(os.path.expanduser(arg or os.environ.get('IDTAP_MODEL_HOME') or '~/idtap-model'))


def sha1_file(path):
    h = hashlib.sha1()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 22), b''):
            h.update(block)
    return h.hexdigest()


def tree_files(tree):
    """{relative path: sha1} of every .py file under tree."""
    out = {}
    for d, dirs, files in os.walk(tree):
        dirs[:] = sorted(x for x in dirs if x != '__pycache__')
        for f in files:
            if f.endswith('.py'):
                p = os.path.join(d, f)
                out[os.path.relpath(p, tree)] = sha1_file(p)
    return dict(sorted(out.items()))


def tree_sha1(files):
    return hashlib.sha1(''.join(f'{k} {v}\n' for k, v in sorted(files.items())).encode()).hexdigest()


def read_pin(home):
    p = os.path.join(home, 'PINNED.json')
    return json.load(open(p)) if os.path.exists(p) else None


def verify(home, check_weights=True):
    """Problems with <home> against its pin, as readable lines (empty = matches)."""
    pin = read_pin(home)
    if pin is None:
        return [f'no PINNED.json in {home}']
    tree = os.path.join(home, 'tree')
    if not os.path.isdir(tree):
        return [f'no code copy at {tree}']
    now, want = tree_files(tree), pin['files']
    problems = [f'changed: {k}' for k in want if k in now and now[k] != want[k]]
    problems += [f'missing: {k}' for k in want if k not in now]
    problems += [f'not in the pin: {k}' for k in now if k not in want]
    w = os.path.join(home, 'weights', WEIGHTS[1])
    if not os.path.exists(w):
        problems.append(f'no weights at {w}')
    elif check_weights and sha1_file(w) != pin['weights']['sha1']:
        problems.append(f'weights differ from the pin: {w}')
    return problems


def _rsync(src, dst, py_only=False):
    os.makedirs(dst if py_only else os.path.dirname(dst), exist_ok=True)
    cmd = ['rsync', '-a', '-e', ' '.join(SSH)] + (['--delete'] if py_only else [])
    if py_only:
        cmd += ['--include=*.py', '--exclude=*', f'{HOST}:{src}/', dst + '/']
    else:
        cmd += [f'{HOST}:{src}', dst]
    subprocess.run(cmd, check=True)


def update(home, yes=False, with_weights=True):
    w_dst = os.path.join(home, 'weights', WEIGHTS[1])
    if not with_weights and not os.path.exists(w_dst):
        print(f'--code-only needs weights already in {home}; run update without it first')
        return 3
    stage = os.path.join(home, '.staging')
    shutil.rmtree(stage, ignore_errors=True)
    print(f'copying from {HOST}:{CLUSTER_ROOT} into {stage} ...', flush=True)
    for src, dst in CODE_DIRS:
        _rsync(f'{CLUSTER_ROOT}/{src}', os.path.join(stage, 'tree', dst), py_only=True)
    for src, dst in CODE_FILES:
        _rsync(f'{CLUSTER_ROOT}/{src}', os.path.join(stage, 'tree', dst))
    w_stage = os.path.join(stage, 'weights', WEIGHTS[1])
    if with_weights:
        # Copy only when the cluster file differs in size or time (rsync's own check), into the staging folder.
        os.makedirs(os.path.dirname(w_stage), exist_ok=True)
        if os.path.exists(w_dst):
            shutil.copy2(w_dst, w_stage)
        _rsync(f'{CLUSTER_ROOT}/{WEIGHTS[0]}', w_stage)

    old_tree, new_tree = os.path.join(home, 'tree'), os.path.join(stage, 'tree')
    old = tree_files(old_tree) if os.path.isdir(old_tree) else {}
    new = tree_files(new_tree)
    added = [k for k in new if k not in old]
    removed = [k for k in old if k not in new]
    changed = [k for k in new if k in old and new[k] != old[k]]
    for k in changed:
        a = open(os.path.join(old_tree, k)).read().splitlines(keepends=True)
        b = open(os.path.join(new_tree, k)).read().splitlines(keepends=True)
        sys.stdout.writelines(difflib.unified_diff(a, b, f'pinned/{k}', f'cluster/{k}'))
    w_old = sha1_file(w_dst) if os.path.exists(w_dst) else None
    w_new = sha1_file(w_stage) if with_weights else w_old
    print(f'\ncode: {len(added)} added, {len(removed)} removed, {len(changed)} changed, '
          f'{len(new) - len(added) - len(changed)} unchanged')
    for k in added:
        print('  added  ', k)
    for k in removed:
        print('  removed', k)
    for k in changed:
        print('  changed', k)
    print('weights:', 'unchanged' if w_new == w_old else f'{(w_old or "none")[:12]} -> {(w_new or "none")[:12]}')
    pin = read_pin(home)
    if pin and not (added or removed or changed) and w_new == w_old and not verify(home):
        print('nothing changed; the pin stays as it is')
        shutil.rmtree(stage, ignore_errors=True)
        return 0
    if not yes:
        if input('replace the pinned copy with this? [y/N] ').strip().lower() != 'y':
            print('left as it was')
            shutil.rmtree(stage, ignore_errors=True)
            return 1
    if os.path.isdir(old_tree):
        shutil.rmtree(old_tree)
    os.replace(new_tree, old_tree)
    if with_weights and w_new != w_old:
        os.makedirs(os.path.dirname(w_dst), exist_ok=True)
        os.replace(w_stage, w_dst)
    shutil.rmtree(stage, ignore_errors=True)
    pin = dict(
        model=MODEL,
        copied_from=f'{HOST}:{CLUSTER_ROOT}',
        paths=[s for s, _ in CODE_DIRS + CODE_FILES],
        copied_at=datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
        tree_sha1=tree_sha1(new),
        files=new,
        weights=dict(path=f'weights/{WEIGHTS[1]}', from_path=f'{CLUSTER_ROOT}/{WEIGHTS[0]}', sha1=w_new,
                     bytes=os.path.getsize(w_dst)),
        settings=(pin or {}).get('settings', SETTINGS),
    )
    with open(os.path.join(home, 'PINNED.json.tmp'), 'w') as f:
        json.dump(pin, f, indent=2)
        f.write('\n')
    os.replace(os.path.join(home, 'PINNED.json.tmp'), os.path.join(home, 'PINNED.json'))
    print(f'pinned {len(new)} files (tree {pin["tree_sha1"][:12]}), weights {(w_new or "none")[:12]} -> {home}/PINNED.json')
    return 0


def snapshot_id(pin):
    return f"{pin['tree_sha1'][:12]}-{pin['weights']['sha1'][:12]}"


def _write_json(path, obj):
    with open(path + '.tmp', 'w') as f:
        json.dump(obj, f, indent=2)
        f.write('\n')
    os.replace(path + '.tmp', path)


def snapshot(home):
    """Freeze <home> (which must match its pin) as SNAPSHOT_ROOT/<id> on the cluster, read-only, and
    write the repo pin naming it. An existing snapshot with the same id is checked, never replaced."""
    problems = verify(home)
    if problems:
        print(f'{home} does not match its pin; fix that first:')
        for p in problems:
            print('  ' + p)
        return 4
    pin = read_pin(home)
    sid = snapshot_id(pin)
    dst = f'{SNAPSHOT_ROOT}/{sid}'
    pin = dict(pin, snapshot=dict(host='slurm-login.csail.mit.edu', path=dst))
    exists = subprocess.run(SSH + [HOST, f'test -e {dst}/PINNED.json']).returncode == 0
    if exists:
        print(f'snapshot {sid} is already on the cluster; checking it ...', flush=True)
    else:
        print(f'writing snapshot {sid} to {HOST}:{dst} ...', flush=True)
        subprocess.run(SSH + [HOST, f'mkdir -p {SNAPSHOT_ROOT} && chmod 2750 {SNAPSHOT_ROOT} && mkdir -p {dst}.partial'], check=True)
        _write_json(os.path.join(home, 'PINNED.json.snapshot'), pin)
        subprocess.run(['rsync', '-a', '-e', ' '.join(SSH), '--exclude=__pycache__',
                        os.path.join(home, 'tree'), os.path.join(home, 'weights'), f'{HOST}:{dst}.partial/'], check=True)
        subprocess.run(['rsync', '-a', '-e', ' '.join(SSH), os.path.join(home, 'PINNED.json.snapshot'),
                        f'{HOST}:{dst}.partial/PINNED.json'], check=True)
        os.remove(os.path.join(home, 'PINNED.json.snapshot'))
        # readable by the hai-res group only (whether the weights may be redistributed is still open),
        # writable by no one; then moved into place in one step
        subprocess.run(SSH + [HOST, f'chgrp -R hai-res {dst}.partial && chmod -R u+rX,g+rX,o-rwx,a-w {dst}.partial && '
                                    f'chmod u+w {dst}.partial && mv {dst}.partial {dst} && chmod a-w {dst}'], check=True)
    # check what is on the cluster against the pin, file by file
    out = subprocess.run(SSH + [HOST, f'cd {dst} && find tree -name "*.py" -type f -print0 | xargs -0 sha1sum && '
                                      f'sha1sum weights/{WEIGHTS[1]}'], check=True, capture_output=True, text=True).stdout
    got = {line.split(None, 1)[1].strip(): line.split()[0] for line in out.splitlines()}
    want = {f'tree/{k}': v for k, v in pin['files'].items()}
    want[f'weights/{WEIGHTS[1]}'] = pin['weights']['sha1']
    if got != want:
        bad = sorted(k for k in set(got) | set(want) if got.get(k) != want.get(k))
        print(f'snapshot {sid} on the cluster does NOT match the pin: {bad[:10]}')
        return 4
    _write_json(os.path.join(home, 'PINNED.json'), pin)
    _write_json(REPO_PIN, pin)
    print(f'snapshot {sid}: {len(pin["files"])} files + weights match; repo pin written to {REPO_PIN} (commit it)')
    return 0


def fetch(home):
    """Install the repo pin's snapshot into <home>, checked file by file. No questions: the pin decides."""
    if not os.path.exists(REPO_PIN):
        print(f'no repo pin at {REPO_PIN}')
        return 3
    pin = json.load(open(REPO_PIN))
    sid, src = snapshot_id(pin), pin['snapshot']['path']
    current = read_pin(home)
    if current and snapshot_id(current) == sid and not verify(home):
        print(f'{home} already has snapshot {sid}')
        return 0
    stage = os.path.join(home, '.staging')
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(os.path.join(stage, 'weights'), exist_ok=True)
    w_dst = os.path.join(home, 'weights', WEIGHTS[1])
    w_stage = os.path.join(stage, 'weights', WEIGHTS[1])
    if os.path.exists(w_dst) and sha1_file(w_dst) == pin['weights']['sha1']:
        shutil.copy2(w_dst, w_stage)  # weights already right: copy the code only
    else:
        print(f'copying the weights ({pin["weights"]["bytes"] / 1e6:.0f} MB) from {HOST}:{src} ...', flush=True)
        subprocess.run(['rsync', '-a', '--chmod=u+w', '-e', ' '.join(SSH), f'{HOST}:{src}/weights/{WEIGHTS[1]}', w_stage], check=True)
    print(f'copying the code from {HOST}:{src} ...', flush=True)
    subprocess.run(['rsync', '-a', '--chmod=u+w', '-e', ' '.join(SSH), f'{HOST}:{src}/tree', stage + '/'], check=True)
    files = tree_files(os.path.join(stage, 'tree'))
    bad = sorted(k for k in set(files) | set(pin['files']) if files.get(k) != pin['files'].get(k))
    if sha1_file(w_stage) != pin['weights']['sha1']:
        bad.append('weights')
    if bad:
        shutil.rmtree(stage, ignore_errors=True)
        print(f'the snapshot does not match the repo pin ({len(bad)} files, e.g. {bad[:5]}); nothing changed')
        return 4
    tree = os.path.join(home, 'tree')
    if os.path.isdir(tree):
        shutil.rmtree(tree)
    os.replace(os.path.join(stage, 'tree'), tree)
    os.makedirs(os.path.dirname(w_dst), exist_ok=True)
    os.replace(w_stage, w_dst)
    shutil.rmtree(stage, ignore_errors=True)
    _write_json(os.path.join(home, 'PINNED.json'), pin)
    print(f'installed snapshot {sid} into {home}')
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('command', choices=('fetch', 'verify', 'update', 'settings', 'snapshot'))
    ap.add_argument('--home')
    ap.add_argument('--yes', action='store_true', help='update without asking')
    ap.add_argument('--code-only', action='store_true', help='update: leave the weights alone')
    a = ap.parse_args()
    home = home_dir(a.home)
    if a.command == 'verify':
        problems = verify(home)
        pin = read_pin(home) or {}
        if problems:
            print(f'{home} does NOT match its pin:')
            for p in problems:
                print('  ' + p)
            return 4
        print(f'{home} matches its pin: {len(pin["files"])} files from {pin["copied_from"]} on {pin["copied_at"]}, '
              f'tree {pin["tree_sha1"][:12]}, weights {pin["weights"]["sha1"][:12]}')
        return 0
    if a.command == 'settings':
        pin = read_pin(home)
        if pin is None:
            print(f'no PINNED.json in {home}; run update first')
            return 3
        old = pin.get('settings', {})
        changes = [(k, old.get(k), SETTINGS.get(k)) for k in sorted(set(old) | set(SETTINGS)) if old.get(k) != SETTINGS.get(k)]
        if not changes:
            print('the pin already has these settings')
            return 0
        for k, o, n in changes:
            print(f'  {k}: {o!r} -> {n!r}')
        if not a.yes and input('write these settings into the pin? [y/N] ').strip().lower() != 'y':
            print('left as it was')
            return 1
        pin['settings'] = SETTINGS
        with open(os.path.join(home, 'PINNED.json.tmp'), 'w') as f:
            json.dump(pin, f, indent=2)
            f.write('\n')
        os.replace(os.path.join(home, 'PINNED.json.tmp'), os.path.join(home, 'PINNED.json'))
        print('settings written')
        return 0
    os.makedirs(home, exist_ok=True)
    if a.command == 'fetch':
        return fetch(home)
    if a.command == 'snapshot':
        return snapshot(home)
    return update(home, yes=a.yes, with_weights=not a.code_only)


if __name__ == '__main__':
    sys.exit(main())
