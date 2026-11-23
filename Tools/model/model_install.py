"""Install one component of the model pack into the model home on this Mac: check the archive, unpack it, build
its Python environment with uv, and verify the result against its pin. The app's "Set up models" runs this after
downloading the pack's files from swara.studio; it needs no cluster access and no tools besides uv.

    python model_install.py --pack DIR --component student [--home ~/idtap-model] [--uv /path/to/uv]

DIR holds manifest.json and the component's archive (make_pack.py). Components: trajectory, student, voice.
stdout carries one JSON event per line ({"event": "phase" | "done" | "error", ...}); everything else goes to
stderr. Exit codes: 0 ok, 2 bad arguments, 3 environment (uv, disk), 5 the archive is missing or damaged,
6 the installed copy does not match its pin. Standard library only, so any Python runs it (the app uses
`uv run --no-project`, which brings its own).
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
EVENTS = sys.stdout
sys.stdout = sys.stderr


def emit(event, **kw):
    EVENTS.write(json.dumps(dict(event=event, **kw)) + '\n')
    EVENTS.flush()


def fail(code, exit_code, message):
    emit('error', code=code, message=message)
    sys.exit(exit_code)


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def unpack(archive, home, paths):
    """Regular files and folders only, inside `home`, and only under the component's own paths."""
    root = os.path.realpath(home)
    stage = os.path.join(home, '.staging-pack')
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(stage)
    sroot = os.path.realpath(stage)
    with tarfile.open(archive) as t:
        keep = []
        for m in t.getmembers():
            target = os.path.realpath(os.path.join(stage, m.name))
            inside = target == sroot or target.startswith(sroot + os.sep)
            owned = any(m.name == p or m.name.startswith(p + '/') for p in paths)
            if (m.isfile() or m.isdir()) and inside and owned:
                keep.append(m)
        t.extractall(stage, members=keep)
    for p in paths:                                   # swap each path in whole, keeping any environment beside it
        src, dst = os.path.join(stage, p), os.path.join(root, p)
        if not os.path.exists(src):
            continue
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.isdir(dst):
            shutil.rmtree(dst)
        elif os.path.exists(dst):
            os.remove(dst)
        os.rename(src, dst)
    shutil.rmtree(stage, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--pack', required=True)
    ap.add_argument('--component', required=True, choices=('trajectory', 'student', 'voice'))
    ap.add_argument('--home', default=os.environ.get('IDTAP_MODEL_HOME') or os.path.join(os.path.expanduser('~'), 'idtap-model'))
    ap.add_argument('--uv', default=shutil.which('uv') or 'uv')
    a = ap.parse_args()
    home = os.path.expanduser(a.home)
    try:
        manifest = json.load(open(os.path.join(a.pack, 'manifest.json')))
        c = manifest['components'][a.component]
        entry = next(f for f in manifest['files'] if f['name'] == c['file'])
    except (OSError, KeyError, StopIteration, ValueError) as e:
        fail('pack', 5, f'No usable manifest for {a.component} in {a.pack}: {e}')
    archive = os.path.join(a.pack, c['file'])
    emit('phase', phase='check')
    if not os.path.exists(archive) or sha256(archive) != entry['sha256']:
        fail('pack', 5, f"{c['file']} is missing or damaged; download it again.")
    if not (shutil.which(a.uv) or os.path.exists(a.uv)):
        fail('environment', 3, 'uv was not found.')
    emit('phase', phase='unpack')
    try:
        os.makedirs(home, exist_ok=True)
        unpack(archive, home, c['paths'])
    except (OSError, tarfile.TarError) as e:
        fail('environment', 3, f'Could not unpack into {home}: {e}')
    emit('phase', phase='environment')
    env_dir = os.path.join(home, c['environment'])
    py = os.path.join(env_dir, 'bin', 'python')
    try:
        if a.component == 'voice':                    # the predictor's own locked environment
            env = dict(os.environ, UV_PROJECT_ENVIRONMENT=env_dir)
            subprocess.run([a.uv, 'sync', '-q', '--frozen', '--extra', 'dev'], cwd=os.path.join(home, 'atsl', 'code'),
                           env=env, check=True, stdout=sys.stderr)
        else:
            if not os.path.exists(py):
                subprocess.run([a.uv, 'venv', '-q', '--python', c['python'], env_dir], check=True, stdout=sys.stderr)
            subprocess.run([a.uv, 'pip', 'install', '-q', '--python', py] + list(c['packages']), check=True, stdout=sys.stderr)
    except subprocess.CalledProcessError as e:
        fail('environment', 3, f'Building the Python environment failed (uv exit {e.returncode}). Check the network and try again.')
    emit('phase', phase='verify')
    if a.component == 'trajectory':
        import model_pin
        problems = model_pin.verify(home)
    elif a.component == 'student':
        import student_pin
        problems = student_pin.verify(os.path.join(home, 'student'))
    else:
        import atsl_pin
        problems = atsl_pin.verify(home)
    if problems:
        fail('pin', 6, 'The installed copy does not match its pin: ' + '; '.join(map(str, problems[:3])))
    emit('done', component=a.component, home=home)


if __name__ == '__main__':
    main()
