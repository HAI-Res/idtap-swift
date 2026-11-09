"""The pinned copy of the trajectory-model code and weights that the IDTAP app transcribes with.

The app never runs the cluster code directly. It runs a copy in <home>/tree plus
<home>/weights, and <home>/PINNED.json records where the copy came from, its sha1s and the
decoding settings the app uses. Updating the copy is a deliberate step that shows the diff
first:

    python model_pin.py verify            # does <home> still match PINNED.json?
    python model_pin.py update            # copy from the cluster, show what changed, ask, re-pin
    python model_pin.py update --yes      # the same without asking (first setup)
    python model_pin.py settings          # set the pin's decoding settings to SETTINGS (shows the change, asks)

<home> is ~/idtap-model, or $IDTAP_MODEL_HOME, or --home. Reads the cluster over `ssh slurm`
and never writes there.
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

HOST = 'slurm'
CLUSTER_ROOT = '/data/hai-res/shared/raymond8/traj_v2'
# (cluster path under CLUSTER_ROOT, path under <home>/tree): only the .py files directly in each folder
CODE_DIRS = [('training/trajectory_transformer', 'training/trajectory_transformer'),
             ('dataset/synthetic', 'dataset/synthetic')]
CODE_FILES = [('dataset/__init__.py', 'dataset/__init__.py'), ('sing_to_idtap.py', 'sing_to_idtap.py')]
WEIGHTS = ('export/rg_world_tx_weights.pt', 'rg_world_tx_weights.pt')
MODEL = 'rg_world_tx'
# The decoding the app uses. Keep in step with TranscriptionSettings.pinned in the app.
SETTINGS = dict(decoding='greedy', rerank=0, cutter='voicing', voicing_gate_db=50.0, overlap_s=0.5,
                octave_margin=1.25, octave_min_s=0.1, octave_skip_types=['cosine'], device='cpu',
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
    cmd = ['rsync', '-a', '--delete'] if py_only else ['rsync', '-a']
    if py_only:
        cmd += ['--include=*.py', '--exclude=*', f'{HOST}:{src}/', dst + '/']
    else:
        cmd += [f'{HOST}:{src}', dst]
    subprocess.run(cmd, check=True)


def update(home, yes=False, with_weights=True):
    stage = os.path.join(home, '.staging')
    shutil.rmtree(stage, ignore_errors=True)
    print(f'copying from {HOST}:{CLUSTER_ROOT} into {stage} ...', flush=True)
    for src, dst in CODE_DIRS:
        _rsync(f'{CLUSTER_ROOT}/{src}', os.path.join(stage, 'tree', dst), py_only=True)
    for src, dst in CODE_FILES:
        _rsync(f'{CLUSTER_ROOT}/{src}', os.path.join(stage, 'tree', dst))
    w_dst = os.path.join(home, 'weights', WEIGHTS[1])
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


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('command', choices=('verify', 'update', 'settings'))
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
    return update(home, yes=a.yes, with_weights=not a.code_only)


if __name__ == '__main__':
    sys.exit(main())
