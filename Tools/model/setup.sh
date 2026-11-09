#!/bin/bash
# One-time setup of the transcription model for the IDTAP app on this Mac (docs/model-integration.md):
# a Python venv with exact versions, then the pinned copy of the model code and weights from the
# cluster (needs `ssh slurm`; reads only). Safe to run again: it keeps an existing venv and shows
# any code change before re-pinning.
#
#   bash Tools/model/setup.sh            # model home ~/idtap-model, or $IDTAP_MODEL_HOME
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
home="${IDTAP_MODEL_HOME:-$HOME/idtap-model}"
mkdir -p "$home"
if [ ! -x "$home/.venv/bin/python" ]; then
    command -v uv >/dev/null || { echo "needs uv: brew install uv (or see https://docs.astral.sh/uv/)"; exit 1; }
    echo "making $home/.venv (about 900 MB) ..."
    uv venv -q --python 3.13 "$home/.venv"
fi
uv pip install -q --python "$home/.venv/bin/python" -r "$here/requirements.txt"
"$home/.venv/bin/python" "$here/model_pin.py" update --home "$home" "$@"
"$home/.venv/bin/python" "$here/model_pin.py" verify --home "$home"
