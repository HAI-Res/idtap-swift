"""The voice separation the IDTAP app runs on this Mac for accompanied recordings, in <model home>/separate:

    .venv/                Python 3.12 with audio-separator
    models/               the denoise roformer and BS-Roformer ep 317 (about 1.5 GB), with their configs
    SEPARATE_PINNED.json  sha1 of each checkpoint, the package versions

    python3 separate_pin.py setup [--models-dir DIR]     # once; safe to run again
    python3 separate_pin.py verify

The checkpoints are copied read-only from the cluster over ssh (as model_pin.py reaches it), or from --models-dir.
Standard library only: the system Python runs it.
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys

MODELS = '/data/hai-res/idtap-synth/sepbake/models'
FILES = {
    'denoise_mel_band_roformer_aufr33_sdr_27.9959.ckpt': '50e00e73340bb0de82c87b3111c69ab855b8d8c0',
    'model_bs_roformer_ep_317_sdr_12.9755.ckpt': '612a0d4c931515be2de01fd234cc77a8b8b4e14c',
    'denoise_mel_band_roformer_aufr33_sdr_27.9959_config.yaml': None,
    'model_bs_roformer_ep_317_sdr_12.9755.yaml': None,
    'download_checks.json': None,
}
PACKAGES = ['audio-separator==0.48.0', 'onnxruntime', 'audioread', 'soundfile', 'imageio-ffmpeg==0.8.2']
# audio-separator and separate_engine call `ffmpeg` by name. An app opened from the Finder has only the system PATH,
# and most Macs have no ffmpeg at all, so the environment carries its own (imageio-ffmpeg's static arm64 build,
# linked as .venv/bin/ffmpeg); a Homebrew one is used if that link is missing.
HOST = os.environ.get('IDTAP_SLURM_HOST', 'slurm-login.csail.mit.edu')


def home_dir(arg=None):
    h = arg or os.environ.get('IDTAP_MODEL_HOME') or os.path.join(os.path.expanduser('~'), 'idtap-model')
    return os.path.join(os.path.expanduser(h), 'separate')


def search_path(home):
    """PATH for anything that runs ffmpeg: the environment's own first, then the caller's, then Homebrew's."""
    return os.pathsep.join([os.path.join(home, '.venv', 'bin'), os.environ.get('PATH', ''), '/opt/homebrew/bin', '/usr/local/bin'])


def ffmpeg(home):
    return shutil.which('ffmpeg', path=search_path(home))


def sha1_file(path):
    h = hashlib.sha1()
    with open(path, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def verify(home, hashes=False):
    """Problems with <home>, as readable lines (empty = ready). hashes=True re-reads the 1.5 GB of checkpoints."""
    if not os.path.exists(os.path.join(home, 'SEPARATE_PINNED.json')):
        return [f'no SEPARATE_PINNED.json in {home}']
    problems = []
    for name, sha in FILES.items():
        p = os.path.join(home, 'models', name)
        if not os.path.exists(p):
            problems.append(f'missing: models/{name}')
        elif hashes and sha and sha1_file(p) != sha:
            problems.append(f'models/{name} differs from the pin')
    if not os.path.exists(os.path.join(home, '.venv', 'bin', 'python')):
        problems.append(f'no environment at {home}/.venv')
    elif not ffmpeg(home):
        problems.append(f'no ffmpeg for {home}/.venv')
    return problems


def setup(home, models_dir):
    os.makedirs(os.path.join(home, 'models'), exist_ok=True)
    if not shutil.which('uv'):
        sys.exit('needs uv: brew install uv')
    py = os.path.join(home, '.venv', 'bin', 'python')
    if not os.path.exists(py):
        print(f'making {home}/.venv ...')
        subprocess.run(['uv', 'venv', '-q', '--python', '3.12', os.path.join(home, '.venv')], check=True)
    subprocess.run(['uv', 'pip', 'install', '-q', '--python', py] + PACKAGES, check=True)
    for name, sha in FILES.items():
        dst = os.path.join(home, 'models', name)
        if os.path.exists(dst) and (sha is None or sha1_file(dst) == sha):
            continue
        if models_dir:
            shutil.copyfile(os.path.join(os.path.expanduser(models_dir), name), dst)
        else:
            user = os.environ.get('IDTAP_SLURM_USER')
            print(f'copying {name} from the cluster ...')
            # one attempt; an ssh failure is reported, never retried
            subprocess.run(['scp', '-q', '-o', 'BatchMode=yes', f"{user + '@' if user else ''}{HOST}:{MODELS}/{name}", dst], check=True)
        if sha and sha1_file(dst) != sha:
            sys.exit(f'{name} does not match its sha1')
    with open(os.path.join(home, 'SEPARATE_PINNED.json'), 'w') as f:
        json.dump({'chain': ['denoise mel-band roformer', 'BS-Roformer ep 317'], 'files': FILES, 'packages': PACKAGES}, f, indent=1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('cmd', choices=('setup', 'verify'))
    ap.add_argument('--home')
    ap.add_argument('--models-dir', help='a folder already holding the checkpoints and configs')
    a = ap.parse_args()
    home = home_dir(a.home)
    if a.cmd == 'setup':
        setup(home, a.models_dir)
    problems = verify(home, hashes=True)
    if problems:
        print(f'{home} is not ready:')
        for p in problems:
            print('  ' + p)
        sys.exit(1)
    print(f'{home} is ready: denoise roformer + BS-Roformer ep 317')


if __name__ == '__main__':
    main()
