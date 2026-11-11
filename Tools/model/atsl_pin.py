"""The pinned copy of the two-pass Klatt predictor (HAI-Res/autotranscribe-synth-loss, Jon Myers) that
the IDTAP app makes voice presets with, in <model home>/atsl:

    code/              `git archive` of one commit: src/, scripts/singer_preset.py, pyproject.toml, uv.lock
    .venv/             built from that commit's uv.lock (`uv sync --frozen --extra dev`)
    ckpt/two_pass_2951084.pt   the tied two-pass model, seed 0 (atsl docs/TWO_PASS.md §6)
    ATSL_PINNED.json   commit, sha1 of every .py file and of the checkpoint

    python atsl_pin.py verify
    python atsl_pin.py update --repo ~/autotranscribe-synth-loss [--commit e8c1f59] [--yes]

`update` reads a local clone (the commit must be on its origin/main), copies the checkpoint
read-only from the cluster over ssh (slurm-login.csail.mit.edu, as model_pin.py reaches it), shows what changed and asks before replacing.
The checkpoint is Jon's file; it stays in the model home and is never committed or bundled.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model_pin as MP  # noqa: E402  (home_dir, sha1_file, tree_files, tree_sha1)

COMMIT = 'e8c1f59'
PATHS = ['src', 'scripts/singer_preset.py', 'pyproject.toml', 'uv.lock', 'README.md']
CKPT_REMOTE = f'{MP.HOST}:/data/hai-res/idtap-synth/snapshots/atsl-two-pass-tie/runs/two_pass_two_pass_2951084/model.pt'
CKPT_NAME = 'two_pass_2951084.pt'
CKPT_SHA1 = '16231602d532dda5b7ba796b5537126f0e55d11a'   # as the "traj · synth voice" session's copy


def atsl_dir(home):
    return os.path.join(home, 'atsl')


def read_pin(home):
    p = os.path.join(atsl_dir(home), 'ATSL_PINNED.json')
    return json.load(open(p)) if os.path.exists(p) else None


def verify(home, check_ckpt=True):
    a, pin = atsl_dir(home), read_pin(home)
    if pin is None:
        return [f'no ATSL_PINNED.json in {a}']
    problems = []
    code = os.path.join(a, 'code')
    now = MP.tree_files(code) if os.path.isdir(code) else {}
    want = pin['files']
    problems += [f'changed: {k}' for k in want if k in now and now[k] != want[k]]
    problems += [f'missing: {k}' for k in want if k not in now]
    problems += [f'not in the pin: {k}' for k in now if k not in want]
    ck = os.path.join(a, 'ckpt', CKPT_NAME)
    if not os.path.exists(ck):
        problems.append(f'no checkpoint at {ck}')
    elif check_ckpt and MP.sha1_file(ck) != pin['checkpoint']['sha1']:
        problems.append(f'checkpoint differs from the pin: {ck}')
    if not os.path.exists(os.path.join(a, '.venv', 'bin', 'python')):
        problems.append(f'no environment at {a}/.venv')
    return problems


def update(home, repo, commit, yes):
    a = atsl_dir(home)
    os.makedirs(a, exist_ok=True)
    repo = os.path.expanduser(repo)
    subprocess.run(['git', '-C', repo, 'fetch', '-q', 'origin'], check=True)
    if subprocess.run(['git', '-C', repo, 'merge-base', '--is-ancestor', commit, 'origin/main']).returncode != 0:
        sys.exit(f'{commit} is not on origin/main of {repo}')
    full = subprocess.run(['git', '-C', repo, 'rev-parse', commit], capture_output=True, text=True, check=True).stdout.strip()
    stage = tempfile.mkdtemp(dir=a)
    with tempfile.TemporaryFile() as tf:
        subprocess.run(['git', '-C', repo, 'archive', commit] + PATHS, stdout=tf, check=True)
        tf.seek(0)
        tarfile.open(fileobj=tf).extractall(os.path.join(stage, 'code'), filter='data')
    old = MP.tree_files(os.path.join(a, 'code')) if os.path.isdir(os.path.join(a, 'code')) else {}
    new = MP.tree_files(os.path.join(stage, 'code'))
    changed = sorted(k for k in set(old) | set(new) if old.get(k) != new.get(k))
    print(f'atsl {full[:12]}: {len(new)} .py files, {len(changed)} differ from the current copy')
    for k in changed[:40]:
        print('  ', k)
    if old and changed and not yes and input('replace the pinned atsl copy? [y/N] ').strip().lower() != 'y':
        shutil.rmtree(stage)
        return 1
    if os.path.isdir(os.path.join(a, 'code')):
        shutil.rmtree(os.path.join(a, 'code'))
    os.replace(os.path.join(stage, 'code'), os.path.join(a, 'code'))
    shutil.rmtree(stage)
    ck = os.path.join(a, 'ckpt', CKPT_NAME)
    os.makedirs(os.path.dirname(ck), exist_ok=True)
    if not os.path.exists(ck):
        subprocess.run(['rsync', '-a', '-e', ' '.join(MP.SSH), CKPT_REMOTE, ck], check=True)
    sha = MP.sha1_file(ck)
    if sha != CKPT_SHA1:
        # Never pin a checkpoint that isn't the expected one: `verify` would pass from then on.
        print(f'error: checkpoint {ck} has sha1 {sha}, not the expected {CKPT_SHA1}.\n'
              f'Move it away and run update again to copy it fresh from {CKPT_REMOTE}.', file=sys.stderr)
        return 1
    env = dict(os.environ, UV_PROJECT_ENVIRONMENT=os.path.join(a, '.venv'))
    subprocess.run(['uv', 'sync', '-q', '--frozen', '--extra', 'dev'], cwd=os.path.join(a, 'code'), env=env, check=True)
    pin = dict(repo='github.com/HAI-Res/autotranscribe-synth-loss', commit=full,
               copied_at=datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
               tree_sha1=MP.tree_sha1(new), files=new,
               checkpoint=dict(path=f'ckpt/{CKPT_NAME}', from_path=CKPT_REMOTE, sha1=sha, bytes=os.path.getsize(ck),
                               model='tied two-pass, seed 0, run 2951084'))
    with open(os.path.join(a, 'ATSL_PINNED.json'), 'w') as f:
        json.dump(pin, f, indent=2)
        f.write('\n')
    print(f'pinned atsl {full[:12]} (tree {pin["tree_sha1"][:12]}), checkpoint {sha[:12]}')
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('command', choices=('verify', 'update'))
    ap.add_argument('--home')
    ap.add_argument('--repo', default='~/autotranscribe-synth-loss')
    ap.add_argument('--commit', default=COMMIT)
    ap.add_argument('--yes', action='store_true')
    a = ap.parse_args()
    home = MP.home_dir(a.home)
    if a.command == 'update':
        return update(home, a.repo, a.commit, a.yes)
    problems = verify(home)
    if problems:
        print('the atsl copy does NOT match its pin:')
        for p in problems:
            print('  ' + p)
        return 4
    pin = read_pin(home)
    print(f'atsl copy matches its pin: {pin["commit"][:12]}, {len(pin["files"])} files, checkpoint {pin["checkpoint"]["sha1"][:12]}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
