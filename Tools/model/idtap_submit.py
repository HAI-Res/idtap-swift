"""Transcribe a recording on the lab's worker instead of this Mac (docs/model-integration.md, "On the lab server"):
copy it to the worker's job folder over ssh, pass on its events, fetch the piece. Standard library only, so the
system Python runs it. A copy of HAI-Res/idtap-transcribe idtap_transcribe/submit.py.

    python3 idtap_submit.py take.wav --out take.json --model student --tonic 220 --voice F
    python3 idtap_submit.py take.wav --out take.json --model rg_world_tx --no-separate

One scp up, one ssh that streams events until the job ends, one scp down. No retries: an ssh failure is reported and
the command stops (repeated failed logins get an address rate-limited).
"""
from __future__ import annotations

import argparse, json, shlex, subprocess, sys, time, uuid
from pathlib import Path

# Follows a job on the worker. While the job waits in incoming/ it says so once (with how many jobs are running
# ahead of it), and every 15 s checks that a worker is there at all: a job in a folder nobody watches would wait
# for ever, so that ends the run ("noworker") and takes the job back out.
FOLLOW = r'''
R=%(root)s; I=%(id)s; n=0; w=0
while :; do
  if [ -d $R/incoming/$I ]; then
    [ $w -eq 0 ] && echo "{\"event\": \"phase\", \"phase\": \"queued\", \"ahead\": $(ls $R/running 2>/dev/null | wc -l | tr -d ' ')}"
    w=$((w+1))
    if [ $((w %% 15)) -eq 0 ] && ! XDG_RUNTIME_DIR=/run/user/$(id -u) systemctl --user is-active --quiet %(unit)s; then
      rm -rf $R/incoming/$I; echo "__END__ noworker"; exit 0
    fi
  fi
  for s in running done failed; do f=$R/$s/$I/events.jsonl; [ -f "$f" ] && break; done
  if [ -f "$f" ]; then m=$(wc -l < "$f"); [ "$m" -gt "$n" ] && { tail -n +$((n+1)) "$f" | head -n $((m-n)); n=$m; }; fi
  [ -d $R/done/$I ] && { tail -n +$((n+1)) $R/done/$I/events.jsonl; echo "__END__ done"; exit 0; }
  [ -d $R/failed/$I ] && { tail -n +$((n+1)) $R/failed/$I/events.jsonl; echo "__END__ failed"; exit 0; }
  sleep 1
done
'''


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("audio", type=Path)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--model", default="student", choices=("student", "rg_world_tx"))
    ap.add_argument("--voice", default="M", choices=("M", "F"))
    ap.add_argument("--title")
    ap.add_argument("--tonic", type=float)
    ap.add_argument("--raga")
    ap.add_argument("--lam", type=float)
    ap.add_argument("--language", help="hin, yue-jyutping or kmr-script_latin: syllables in that phoneme pack; for hin and yue the words come from a recogniser")
    ap.add_argument("--no-separate", action="store_true", help="the recording is solo voice or already a vocal stem")
    ap.add_argument("--host", default="mobile01")
    ap.add_argument("--root", default="/scratch/jonmyers/idtap-worker/jobs")
    ap.add_argument("--unit", default="idtap-worker", help="the worker's systemd user unit on the host")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    jid = time.strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:6]
    job = {"audio": "audio" + a.audio.suffix, "model": a.model, "voice": a.voice, "title": a.title or a.audio.stem,
           "separate": not a.no_separate}
    for k in ("tonic", "raga", "lam", "language"):
        if getattr(a, k) is not None:
            job[k] = getattr(a, k)
    d = f"{a.root}/incoming/{jid}"
    ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=20", a.host]

    def run(cmd, **k):
        r = subprocess.run(cmd, **k)
        if r.returncode != 0:
            sys.exit(f"{' '.join(cmd[:4])} ... failed (exit {r.returncode}); not retrying")
        return r
    def say(event, **k):                        # the helper's own events, in the worker's format
        if not a.quiet:
            print(json.dumps(dict(event=event, **k)), flush=True)
    say("phase", phase="upload")
    run(ssh + [f"umask 077; mkdir -p {d} && touch {d}/.uploading && cat > {d}/job.json <<'J'\n{json.dumps(job)}\nJ"])
    run(["scp", "-q", str(a.audio), f"{a.host}:{d}/{job['audio']}"])
    run(ssh + [f"rm {d}/.uploading"])
    p = subprocess.Popen(ssh + [FOLLOW % {"root": shlex.quote(a.root), "id": jid, "unit": shlex.quote(a.unit)}], stdout=subprocess.PIPE, text=True)
    end = None
    for line in p.stdout:
        line = line.strip()
        if line.startswith("__END__"):
            end = line.split()[1]; break
        if line and not a.quiet:
            print(line, flush=True)
    p.wait()
    if end == "noworker":
        say("error", code="environment", message="The lab server's transcription worker isn't running, so nothing "
            "would pick the recording up. It has been taken back off the server. Ask the lab to start the worker, "
            "or run on this Mac.")
        sys.exit(f"job {jid}: no worker on {a.host}")
    if end != "done":
        sys.exit(f"job {jid} {end or 'lost (ssh ended)'}")
    run(["scp", "-q", f"{a.host}:{a.root}/done/{jid}/piece.json", str(a.out)])
    print(f"piece: {a.out.resolve()}", file=sys.stderr)


if __name__ == "__main__":
    main()
