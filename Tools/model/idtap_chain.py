"""Separate the voice, then run a model helper on the stem, as one helper for the app. Standard library only
(the system Python runs it); each step runs in its own environment.

    python3 idtap_chain.py --audio mix.wav --home ~/idtap-model -- <model python> <model helper> ... {STEM} ...

Everything after `--` is the model helper's command, with {STEM} where the vocal stem's path goes. Events from
both steps are passed on unchanged. The exit code is the failing step's. The stem and the separator's files
are deleted when the run ends.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import helper_guard  # noqa: E402
import separate_pin  # noqa: E402


def main():
    if '--' not in sys.argv:
        sys.exit(2)
    i = sys.argv.index('--')
    ap = argparse.ArgumentParser()
    ap.add_argument('--audio', required=True)
    ap.add_argument('--home')
    a = ap.parse_args(sys.argv[1:i])
    model_cmd = sys.argv[i + 1:]
    helper_guard.install()                     # this process leads the group; both steps are in it
    work = tempfile.mkdtemp(prefix='idtap-separate-')
    try:
        sep_py = os.path.join(separate_pin.home_dir(a.home), '.venv', 'bin', 'python')
        if not os.path.exists(sep_py):
            print(json.dumps({'event': 'error', 'code': 'environment', 'message':
                              "Voice separation isn't set up on this Mac. Run: python3 '" + os.path.join(HERE, 'separate_pin.py') + "' setup"}), flush=True)
            return 3
        cmd = [sep_py, os.path.join(HERE, 'idtap_separate.py'), '--audio', a.audio, '--work', work]
        if a.home:
            cmd += ['--home', a.home]
        stem = None
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, text=True)
        for line in p.stdout:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get('event') == 'separated':
                stem = e.get('stem')
            sys.stdout.write(line)
            sys.stdout.flush()
        rc = p.wait()
        if rc != 0 or not stem:
            return rc or 6
        p = subprocess.Popen([stem if x == '{STEM}' else x for x in model_cmd], stdout=subprocess.PIPE, text=True)
        for line in p.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()
        return p.wait()
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == '__main__':
    sys.exit(main())
