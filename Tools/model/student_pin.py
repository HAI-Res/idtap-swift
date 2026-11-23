"""The pinned copy of the student (amortized refiner, HAI-Res/autotranscribe-synth-loss) that the IDTAP app
transcribes with on this Mac, in <model home>/student:

    src/                  the atsl package at one commit of main (src/atsl only)
    .venv/                Python 3.12 with the packages below
    ckpt/amortized.pt     the checkpoint; ckpt/thresholds.json its calibrated thresholds
    STUDENT_PINNED.json   commit, sha1 of every .py file, of the checkpoint and of the thresholds

    python3 student_pin.py setup [--repo ~/autotranscribe-synth-loss]     # once; safe to run again
    python3 student_pin.py verify

`setup` takes the code from a local clone when --repo is given, otherwise from GitHub with `gh` (the repo is
private). The checkpoint is copied read-only from the cluster over ssh, as model_pin.py reaches it. Standard
library only: the system Python runs it.
"""
import argparse
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile

REPO = 'HAI-Res/autotranscribe-synth-loss'
COMMIT = '90f63c49db8cef065f7257aecc26cbc51a128ea5'       # feat/syllable-text (text output, shape rules, type weights)
RUN = '/data/hai-res/idtap-synth/runs/amortized/v5_w3'    # student v5_w3: targets_v4, text, type-weighted loss
CKPT_SHA1 = '970bce9a448f3a3aa047d39dda7d78323debbc27'
THRESHOLDS_SHA1 = 'f549afad007a37cda219a42195269bc0f23ae641'
MODEL = 'student-v5_w3'
# transformers and pycantonese are for the lyrics step (lyrics.py: Whisper, then forced alignment)
PACKAGES = ['torch==2.13.0', 'numpy', 'scipy', 'librosa', 'numba', 'soundfile', 'idtap==0.1.60',
            'transformers==5.24.0', 'pycantonese==5.0.0']
HOST = os.environ.get('IDTAP_SLURM_HOST', 'slurm-login.csail.mit.edu')


def home_dir(arg=None):
    h = arg or os.environ.get('IDTAP_MODEL_HOME') or os.path.join(os.path.expanduser('~'), 'idtap-model')
    return os.path.join(os.path.expanduser(h), 'student')


def sha1_file(path):
    h = hashlib.sha1()
    with open(path, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def tree_files(root):
    out = {}
    for d, _, files in os.walk(root):
        for f in files:
            if f.endswith('.py'):
                p = os.path.join(d, f)
                out[os.path.relpath(p, root)] = sha1_file(p)
    return out


def read_pin(home):
    p = os.path.join(home, 'STUDENT_PINNED.json')
    return json.load(open(p)) if os.path.exists(p) else None


def verify(home):
    """Problems with <home> against its pin, as readable lines (empty = matches)."""
    pin = read_pin(home)
    if pin is None:
        return [f'no STUDENT_PINNED.json in {home}']
    problems = []
    if pin.get('commit') != COMMIT:
        problems.append(f"this Mac has the student at {pin.get('commit', '?')[:12]}, the app expects {COMMIT[:12]}")
    now, want = tree_files(os.path.join(home, 'src')), pin['files']
    problems += [f'changed: {k}' for k in want if k in now and now[k] != want[k]]
    problems += [f'missing: {k}' for k in want if k not in now]
    problems += [f'not in the pin: {k}' for k in now if k not in want]
    for name, sha in (('amortized.pt', CKPT_SHA1), ('thresholds.json', THRESHOLDS_SHA1)):
        p = os.path.join(home, 'ckpt', name)
        if not os.path.exists(p):
            problems.append(f'no {name} in {home}/ckpt')
        elif sha1_file(p) != sha:
            problems.append(f'{name} differs from the pin')
    if not os.path.exists(os.path.join(home, '.venv', 'bin', 'python')):
        problems.append(f'no environment at {home}/.venv')
    return problems


def _extract(t, dst, members=None):
    """Regular files and folders only, inside dst (the system Python is 3.9: no extraction filters)."""
    root = os.path.realpath(dst)
    keep = []
    for m in (members if members is not None else t.getmembers()):
        target = os.path.realpath(os.path.join(dst, m.name))
        if (m.isfile() or m.isdir()) and (target == root or target.startswith(root + os.sep)):
            keep.append(m)
    t.extractall(dst, members=keep)


def _code(home, repo):
    stage = os.path.join(home, '.staging')
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(stage)
    if repo:
        repo = os.path.expanduser(repo)
        subprocess.run(['git', '-C', repo, 'cat-file', '-e', COMMIT + '^{commit}'], check=True)
        data = subprocess.run(['git', '-C', repo, 'archive', COMMIT, 'src/atsl'], check=True, capture_output=True).stdout
        _extract(tarfile.open(fileobj=io.BytesIO(data)), stage)
    else:
        data = subprocess.run(['gh', 'api', f'repos/{REPO}/tarball/{COMMIT}'], check=True, capture_output=True).stdout
        with tarfile.open(fileobj=io.BytesIO(data)) as t:
            top = t.getnames()[0].split('/')[0]
            _extract(t, stage, [m for m in t.getmembers() if m.name.startswith(top + '/src/atsl')])
        os.rename(os.path.join(stage, top, 'src'), os.path.join(stage, 'src'))
    dst = os.path.join(home, 'src')
    shutil.rmtree(dst, ignore_errors=True)
    os.rename(os.path.join(stage, 'src'), dst)
    shutil.rmtree(stage, ignore_errors=True)


def setup(home, repo, ckpt_dir):
    os.makedirs(os.path.join(home, 'ckpt'), exist_ok=True)
    if not shutil.which('uv'):
        sys.exit('needs uv: brew install uv')
    py = os.path.join(home, '.venv', 'bin', 'python')
    if not os.path.exists(py):
        print(f'making {home}/.venv ...')
        subprocess.run(['uv', 'venv', '-q', '--python', '3.12', os.path.join(home, '.venv')], check=True)
    subprocess.run(['uv', 'pip', 'install', '-q', '--python', py] + PACKAGES, check=True)
    print('fetching the code ...')
    _code(home, repo)
    for name, sha in (('amortized.pt', CKPT_SHA1), ('thresholds.json', THRESHOLDS_SHA1)):
        dst = os.path.join(home, 'ckpt', name)
        if os.path.exists(dst) and sha1_file(dst) == sha:
            continue
        if ckpt_dir:
            shutil.copyfile(os.path.join(os.path.expanduser(ckpt_dir), name), dst)
        else:
            user = os.environ.get('IDTAP_SLURM_USER')
            print(f'copying {name} from the cluster ...')
            # one attempt; an ssh failure is reported, never retried
            subprocess.run(['scp', '-q', '-o', 'BatchMode=yes', f"{user + '@' if user else ''}{HOST}:{RUN}/{name}", dst], check=True)
    pin = {'model': MODEL, 'repo': REPO, 'commit': COMMIT, 'run': RUN, 'files': tree_files(os.path.join(home, 'src')),
           'checkpoint': {'sha1': CKPT_SHA1}, 'thresholds': {'sha1': THRESHOLDS_SHA1}, 'packages': PACKAGES}
    with open(os.path.join(home, 'STUDENT_PINNED.json.tmp'), 'w') as f:
        json.dump(pin, f, indent=1)
    os.replace(os.path.join(home, 'STUDENT_PINNED.json.tmp'), os.path.join(home, 'STUDENT_PINNED.json'))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('cmd', choices=('setup', 'verify'))
    ap.add_argument('--home')
    ap.add_argument('--repo', help='a local clone of autotranscribe-synth-loss to take the code from')
    ap.add_argument('--ckpt-dir', help='a folder already holding amortized.pt and thresholds.json')
    a = ap.parse_args()
    home = home_dir(a.home)
    if a.cmd == 'setup':
        setup(home, a.repo, a.ckpt_dir)
    problems = verify(home)
    if problems:
        print(f'{home} does not match the pin:')
        for p in problems:
            print('  ' + p)
        sys.exit(1)
    pin = read_pin(home)
    print(f"{home} matches its pin: {MODEL}, code {pin['commit'][:12]}, {len(pin['files'])} files")


if __name__ == '__main__':
    main()
