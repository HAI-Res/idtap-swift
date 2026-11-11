"""Stop a helper, and everything it started, when the app stops it or goes away.

The app runs each helper as a child process. macOS does not kill children when their parent
quits or crashes, and a SIGTERM to the helper alone does not reach what the helper started
(singer_preset.py, afconvert). So a helper calls install() first:

- it becomes the leader of its own process group (pgid = its pid), so its children are in that
  group, and the app stops a run by signalling the group (HelperProcesses.stop in the app);
- on SIGTERM or SIGINT sent to the helper alone, it passes the signal on to the group and exits;
- a small shell watcher in the group checks every second that the app is still running; when
  it has gone (quit, crash, force quit), the watcher stops the group: SIGTERM, then SIGKILL 3 s
  later. It is a separate process, not a Python thread, because a Python thread (and a Python
  signal handler) waits while the main thread is inside a long C call such as loading the model:
  measured 2026-11-10, a watchdog thread took ~12 s to notice.
"""
import os
import signal
import subprocess
import sys

# $1 the app, $2 this helper (= the group). Ends quietly when the helper ends first.
WATCHER = ('trap "" TERM INT; '
           'while kill -0 "$1" 2>/dev/null; do '
           'kill -0 "$2" 2>/dev/null || exit 0; sleep 1; done; '
           'kill -TERM -"$2" 2>/dev/null; sleep 3; kill -KILL -"$2" 2>/dev/null')


def _stop_group(signum, _frame):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)           # the group signal reaches us too
    try:
        os.killpg(os.getpgrp(), signal.SIGTERM)
    except OSError:
        pass
    sys.stderr.flush()
    os._exit(128 + signum)


def install():
    try:
        os.setpgid(0, 0)
    except OSError:                                         # already a group leader
        pass
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, _stop_group)
    subprocess.Popen(['/bin/sh', '-c', WATCHER, 'helper-guard', str(os.getppid()), str(os.getpid())],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
