"""Make the model pack the app's "Set up models" downloads from swara.studio (GET /models/manifest and
/models/file/<name>, idtap-platform server/modelRoutes.ts): the lab's own model files, taken from a model home
that is set up and verified on this Mac.

    python3 make_pack.py OUT_DIR [--home ~/idtap-model]

OUT_DIR gets manifest.json and one .tar.gz per component:
    trajectory   the trajectory model (rg_world_tx): tree/, weights/, PINNED.json
    student      the student: student/src, student/ckpt, student/STUDENT_PINNED.json
    voice        the two-pass Klatt predictor for voice presets: atsl/code, atsl/ckpt, atsl/ATSL_PINNED.json
Each archive unpacks into the model home as it stands here (no environments, no caches). The manifest lists every
file with its size and sha256, and says per component which archive it needs, the Python version and the packages
of its environment. Separation models and the lyrics recognisers are public and are fetched from their own homes.
A component whose home does not verify against its pin is refused. Standard library only.
"""
import argparse
import hashlib
import json
import os
import sys
import tarfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import atsl_pin  # noqa: E402
import model_pin  # noqa: E402
import student_pin  # noqa: E402


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def archive(out, home, paths):
    """paths (relative to home) -> out (.tar.gz), without environments, caches or macOS droppings; stable order."""
    def keep(ti):
        base = os.path.basename(ti.name)
        if base in ('.venv', '__pycache__', '.DS_Store', '.staging') or base.endswith('.pyc'):
            return None
        ti.uid = ti.gid = 0; ti.uname = ti.gname = ''
        return ti
    with tarfile.open(out, 'w:gz', compresslevel=6) as t:
        for p in paths:
            t.add(os.path.join(home, p), arcname=p, filter=keep)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('out')
    ap.add_argument('--home', default=os.path.join(os.path.expanduser('~'), 'idtap-model'))
    a = ap.parse_args()
    home = os.path.expanduser(a.home)
    os.makedirs(a.out, exist_ok=True)
    reqs = [l.strip() for l in open(os.path.join(HERE, 'requirements.txt')) if l.strip() and not l.lstrip().startswith('#')]
    student_home = os.path.join(home, 'student')
    checks = {'trajectory': model_pin.verify(home), 'student': [p for p in student_pin.verify(student_home) if 'environment' not in p],
              'voice': atsl_pin.verify(home)}
    for name, problems in checks.items():
        if problems:
            sys.exit(f'{name}: {home} does not match its pin, not packing it:\n  ' + '\n  '.join(map(str, problems[:6])))
    import model_install
    for name, pin in (('trajectory', model_pin.read_pin(home)), ('student', student_pin.read_pin(student_home)), ('voice', atsl_pin.read_pin(home))):
        why = model_install.pin_mismatch(name, pin)
        if why:
            sys.exit(f'{name}: {home} is not the model this checkout pins ({why}); not packing it')
    spin = student_pin.read_pin(student_home)
    tpin = model_pin.read_pin(home)
    apin = atsl_pin.read_pin(home)
    components = {
        'trajectory': {'title': 'Trajectory model', 'paths': ['tree', 'weights', 'PINNED.json'], 'python': '3.13',
                       'environment': '.venv', 'packages': reqs, 'pin': {'model': tpin.get('model'), 'tree_sha1': tpin.get('tree_sha1'), 'weights': tpin.get('weights')}},
        'student': {'title': 'Student model', 'paths': ['student/src', 'student/ckpt', 'student/STUDENT_PINNED.json'], 'python': '3.12',
                    'environment': 'student/.venv', 'packages': student_pin.PACKAGES,
                    'pin': {'model': spin.get('model'), 'commit': spin.get('commit')}},
        'voice': {'title': 'Voice presets', 'paths': ['atsl/code', 'atsl/ckpt', 'atsl/ATSL_PINNED.json'], 'python': None,
                  'environment': 'atsl/.venv', 'packages': None, 'pin': {'commit': (apin or {}).get('commit')}},
    }
    files = []
    for name, c in components.items():
        tmp = os.path.join(a.out, name + '.tar.gz.tmp')
        archive(tmp, home, c['paths'])
        digest = sha256(tmp)
        fn = f'{name}-{digest[:12]}.tar.gz'
        os.replace(tmp, os.path.join(a.out, fn))
        c['file'] = fn
        files.append({'name': fn, 'size': os.path.getsize(os.path.join(a.out, fn)), 'sha256': digest})
        print(f'{fn}  {files[-1]["size"] / 1e6:.1f} MB')
    manifest = {'version': 1, 'made': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), 'components': components, 'files': files}
    with open(os.path.join(a.out, 'manifest.json'), 'w') as f:
        json.dump(manifest, f, indent=1)
    print(f'manifest.json: {len(files)} files, {sum(x["size"] for x in files) / 1e6:.0f} MB in {a.out}')


if __name__ == '__main__':
    main()
