#!/bin/bash
# One-time setup of the transcription model for the IDTAP app on this Mac (docs/model-integration.md):
# a Python venv with exact versions, then the frozen model snapshot named by this folder's
# PINNED.json, copied from the cluster (needs ssh access to slurm-login.csail.mit.edu with a key; reads
# only). Safe to run again: it keeps an existing venv and skips what is already right.
#
#   bash Tools/model/setup.sh            # model home ~/idtap-model, or $IDTAP_MODEL_HOME
#   IDTAP_SLURM_USER=<csail username> bash Tools/model/setup.sh   # if your Mac username differs
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
home="${IDTAP_MODEL_HOME:-$HOME/idtap-model}"
mkdir -p "$home"
# uv installs the packages on every run, not only when the venv is made
command -v uv >/dev/null || { echo "needs uv: brew install uv (or see https://docs.astral.sh/uv/)"; exit 1; }
if [ ! -x "$home/.venv/bin/python" ]; then
    echo "making $home/.venv (about 900 MB) ..."
    uv venv -q --python 3.13 "$home/.venv"
fi
# exactly the locked packages, hash-checked (requirements.txt; made from requirements.in)
uv pip sync -q --python "$home/.venv/bin/python" "$here/requirements.txt"
"$home/.venv/bin/python" "$here/model_pin.py" fetch --home "$home" "$@"
"$home/.venv/bin/python" "$here/model_pin.py" verify --home "$home" "$@"
