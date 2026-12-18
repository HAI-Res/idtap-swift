"""Install one component of the model pack into the model home on this Mac: check the archive, unpack it, build
its Python environment with uv, and verify the result against its pin. The app's "Set up models" runs this after
downloading the pack's files from swara.studio; it needs no cluster access and no tools besides uv.

    python model_install.py --pack DIR --component student [--home ~/idtap-model] [--uv /path/to/uv]

DIR holds manifest.json and the component's archive (make_pack.py). Components from the pack: trajectory,
student, voice. Two more need no pack, as their files are public: `separate` (the voice separation models, about
1.5 GB, fetched by audio-separator from its own model hosts and checked against separate_pin's sha1s) and `lyrics`
(Whisper large-v3 and the MMS aligner, about 7 GB, fetched from Hugging Face into its usual cache by the
student's environment, so the student goes in first).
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


# What each pack component owns in the model home. Fixed here, not read from the manifest: a manifest only names
# the archive and its hash, so a bad one cannot point the installer at other folders.
PACK = {
    'trajectory': dict(paths=['tree', 'weights'], pin='PINNED.json', environment='.venv', python='3.13'),
    'student': dict(paths=['student/src', 'student/ckpt'], pin='student/STUDENT_PINNED.json', environment='student/.venv', python='3.12'),
    'voice': dict(paths=['atsl/code', 'atsl/ckpt'], pin='atsl/ATSL_PINNED.json', environment='atsl/.venv', python=None),
}


def same_commit(x, y):
    return bool(x) and bool(y) and (str(x).startswith(str(y)) or str(y).startswith(str(x)))


def pin_mismatch(component, pin):
    """Why `pin` (the manifest's summary, or an installed pin file) is not the model this app was built for, or None."""
    if not isinstance(pin, dict):
        return 'it does not say which model it holds'
    if component == 'student':
        import student_pin
        if pin.get('commit') != student_pin.COMMIT:
            return f"it holds the student at {str(pin.get('commit'))[:12]}, this app expects {student_pin.COMMIT[:12]}"
    elif component == 'trajectory':
        import model_pin
        built = json.load(open(model_pin.REPO_PIN))
        if pin.get('tree_sha1') != built.get('tree_sha1') or ('weights' in pin and pin['weights'] != built.get('weights')):
            return f"it holds model {str(pin.get('tree_sha1'))[:12]}, this app expects {built.get('tree_sha1', '')[:12]}"
    else:
        import atsl_pin
        if not same_commit(pin.get('commit'), atsl_pin.COMMIT):
            return f"it holds the voice model at {str(pin.get('commit'))[:12]}, this app expects {atsl_pin.COMMIT}"
    return None


def stage_archive(archive, home, spec):
    """Unpack into <home>/.staging-pack: regular files and folders only, and only what the component owns."""
    stage = os.path.join(home, '.staging-pack')
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(stage)
    sroot = os.path.realpath(stage)
    owned_paths = spec['paths'] + [spec['pin']]
    with tarfile.open(archive) as t:
        keep = []
        for m in t.getmembers():
            target = os.path.realpath(os.path.join(stage, m.name))
            inside = target == sroot or target.startswith(sroot + os.sep)
            owned = any(m.name == p or m.name.startswith(p + '/') for p in owned_paths)
            if (m.isfile() or m.isdir()) and inside and owned:
                keep.append(m)
        t.extractall(stage, members=keep, filter='data')
    return stage


def swap_in(stage, home, spec):
    """Replace the component's folders with the staged ones. The pin file stays in staging until the environment
    is built and the copy verified: the app reads the pin file as "installed"."""
    for p in spec['paths']:
        src, dst = os.path.join(stage, p), os.path.join(home, p)
        if not os.path.exists(src):
            continue
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.isdir(dst):
            shutil.rmtree(dst)
        elif os.path.exists(dst):
            os.remove(dst)
        os.rename(src, dst)


def run(cmd, what, **kw):
    """Run cmd; on failure say what went wrong in the command's own words (its last line of output), not only its exit code."""
    try:
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **kw)
    except OSError as e:
        fail('environment', 3, f'{what} failed ({e}).')
    sys.stderr.write(r.stdout or '')
    if r.returncode:
        last = next((l.strip() for l in reversed((r.stdout or '').splitlines()) if l.strip()), f'exit status {r.returncode}')
        fail('environment', 3, f'{what} failed: {last[-300:]}')


def install_separate(home, uv):
    """The separation environment and its two public checkpoints, as separate_pin.setup leaves them."""
    import separate_pin as S
    sep = os.path.join(home, 'separate')
    models = os.path.join(sep, 'models')
    os.makedirs(models, exist_ok=True)
    emit('phase', phase='environment')
    py = os.path.join(sep, '.venv', 'bin', 'python')
    if not os.path.exists(py):
        run([uv, 'venv', '-q', '--python', '3.12', os.path.join(sep, '.venv')], 'Making the Python environment')
    run([uv, 'pip', 'install', '-q', '--python', py] + S.PACKAGES, 'Installing the separation packages')
    link = os.path.join(sep, '.venv', 'bin', 'ffmpeg')
    if not os.path.exists(link):
        r = subprocess.run([py, '-c', 'import imageio_ffmpeg; print(imageio_ffmpeg.get_ffmpeg_exe())'], capture_output=True, text=True)
        if r.returncode or not os.path.exists(r.stdout.strip()):
            fail('environment', 3, f'The separation environment has no ffmpeg: {(r.stderr or r.stdout).strip()[-300:]}')
        if os.path.lexists(link):
            os.remove(link)
        os.symlink(r.stdout.strip(), link)
    env = dict(os.environ, PATH=S.search_path(sep))
    emit('phase', phase='download')
    want = [n for n, sha in S.FILES.items() if sha and not (os.path.exists(os.path.join(models, n))
                                                             and S.sha1_file(os.path.join(models, n)) == sha)]
    if want:
        code = ('import sys, tempfile\nfrom audio_separator.separator import Separator\n'
                's = Separator(model_file_dir=sys.argv[1], output_dir=tempfile.mkdtemp())\n'
                'for n in sys.argv[2:]:\n    s.download_model_files(n)\n')
        run([py, '-c', code, models] + want, 'Downloading the separation models', env=env)
    emit('phase', phase='verify')
    for n, sha in S.FILES.items():
        p = os.path.join(models, n)
        if not os.path.exists(p):
            fail('pin', 6, f'{n} did not arrive; try again.')
        if sha and S.sha1_file(p) != sha:
            fail('pin', 6, f'{n} is not the pinned file.')
    with open(os.path.join(sep, 'SEPARATE_PINNED.json'), 'w') as f:
        json.dump({'chain': ['denoise mel-band roformer', 'BS-Roformer ep 317'], 'files': S.FILES, 'packages': S.PACKAGES}, f, indent=1)
    emit('done', component='separate', home=home)


def install_lyrics(home):
    """Fetch the recogniser and the aligner (each language's adapter) by loading them once in the student's environment."""
    py = os.path.join(home, 'student', '.venv', 'bin', 'python')
    if not os.path.exists(py):
        fail('environment', 3, 'Set up the syllable proposer-refiner model first: the lyrics step runs in its environment.')
    emit('phase', phase='download')
    code = ('import sys\nsys.path.insert(0, sys.argv[1])\nimport lyrics as L\n'
            'from transformers import AutoProcessor, Wav2Vec2ForCTC, WhisperForConditionalGeneration, WhisperProcessor\n'
            'WhisperProcessor.from_pretrained(L.WHISPER); WhisperForConditionalGeneration.from_pretrained(L.WHISPER)\n'
            'for k in L.LANGS.values():\n'
            '    AutoProcessor.from_pretrained(L.ALIGNER, target_lang=k["mms"])\n'
            '    Wav2Vec2ForCTC.from_pretrained(L.ALIGNER, target_lang=k["mms"], ignore_mismatched_sizes=True)\n')
    run([py, '-c', code, HERE], 'Downloading the lyrics recognisers')
    with open(os.path.join(home, 'student', 'LYRICS_READY.json'), 'w') as f:
        json.dump({'ready': True}, f)
    emit('done', component='lyrics', home=home)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--pack')
    ap.add_argument('--component', required=True, choices=('trajectory', 'student', 'voice', 'separate', 'lyrics'))
    ap.add_argument('--home', default=os.environ.get('IDTAP_MODEL_HOME') or os.path.join(os.path.expanduser('~'), 'idtap-model'))
    ap.add_argument('--uv', default=shutil.which('uv') or 'uv')
    a = ap.parse_args()
    home = os.path.expanduser(a.home)
    if a.component in ('separate', 'lyrics'):
        if a.component == 'separate' and not (shutil.which(a.uv) or os.path.exists(a.uv)):
            fail('environment', 3, 'uv was not found.')
        os.makedirs(home, exist_ok=True)
        return install_separate(home, a.uv) if a.component == 'separate' else install_lyrics(home)
    if not a.pack:
        fail('pack', 5, f'{a.component} needs --pack.')
    spec = PACK[a.component]
    try:
        manifest = json.load(open(os.path.join(a.pack, 'manifest.json')))
        c = manifest['components'][a.component]
        entry = next(f for f in manifest['files'] if f['name'] == c['file'])
        name = entry['name']
        if os.path.basename(name) != name:
            raise ValueError('bad file name')
    except (OSError, KeyError, StopIteration, ValueError, TypeError) as e:
        fail('pack', 5, f'No usable manifest for {a.component} in {a.pack}: {e}')
    archive = os.path.join(a.pack, name)
    emit('phase', phase='check')
    if not os.path.exists(archive) or sha256(archive) != entry['sha256']:
        fail('pack', 5, f'{name} is missing or damaged; download it again.')
    why = pin_mismatch(a.component, c.get('pin'))      # before anything on disk is touched
    if why:
        fail('pin', 6, f'This pack is not for this copy of IDTAP: {why}. Nothing was changed.')
    if not (shutil.which(a.uv) or os.path.exists(a.uv)):
        fail('environment', 3, 'uv was not found.')
    emit('phase', phase='unpack')
    pin_dst = os.path.join(home, spec['pin'])
    try:
        os.makedirs(home, exist_ok=True)
        stage = stage_archive(archive, home, spec)
        staged_pin = os.path.join(stage, spec['pin'])
        why = pin_mismatch(a.component, json.load(open(staged_pin)))
        if why:
            shutil.rmtree(stage, ignore_errors=True)
            fail('pin', 6, f'This pack is not for this copy of IDTAP: {why}. Nothing was changed.')
        if os.path.exists(pin_dst):                   # not installed again until this run has verified it
            os.remove(pin_dst)
        swap_in(stage, home, spec)
    except (OSError, ValueError, tarfile.TarError) as e:
        fail('environment', 3, f'Could not unpack into {home}: {e}')
    emit('phase', phase='environment')
    env_dir = os.path.join(home, spec['environment'])
    py = os.path.join(env_dir, 'bin', 'python')
    try:
        if a.component == 'voice':                    # the predictor's own locked environment
            env = dict(os.environ, UV_PROJECT_ENVIRONMENT=env_dir)
            subprocess.run([a.uv, 'sync', '-q', '--frozen', '--extra', 'dev'], cwd=os.path.join(home, 'atsl', 'code'),
                           env=env, check=True, stdout=sys.stderr)
        else:
            if not os.path.exists(py):
                subprocess.run([a.uv, 'venv', '-q', '--python', spec['python'], env_dir], check=True, stdout=sys.stderr)
            if a.component == 'trajectory':           # exactly the locked, hash-checked packages (as setup.sh)
                subprocess.run([a.uv, 'pip', 'sync', '-q', '--python', py, os.path.join(HERE, 'requirements.txt')],
                               check=True, stdout=sys.stderr)
            else:
                import student_pin
                subprocess.run([a.uv, 'pip', 'install', '-q', '--python', py] + list(student_pin.PACKAGES),
                               check=True, stdout=sys.stderr)
    except (subprocess.CalledProcessError, OSError) as e:
        fail('environment', 3, f'Building the Python environment failed ({e}). Check the network and try again.')
    emit('phase', phase='verify')
    os.makedirs(os.path.dirname(pin_dst), exist_ok=True)
    os.rename(staged_pin, pin_dst)
    shutil.rmtree(stage, ignore_errors=True)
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
        os.remove(pin_dst)
        fail('pin', 6, 'The installed copy does not match its pin: ' + '; '.join(map(str, problems[:3])))
    emit('done', component=a.component, home=home)


if __name__ == '__main__':
    import helper_guard
    helper_guard.install()                            # Stop, or the app going away, ends uv and the downloads too
    main()
