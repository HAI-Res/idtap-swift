#!/usr/bin/env bash
# Pull test fixtures (transcription docs, raga docs, recording docs, media) from the CSAIL box
# into ~/Documents/2026/MIT/projects/idtap/idtap-fixtures (override with IDTAP_FIXTURES).
#
# Run from an INTERACTIVE shell — it needs the 1Password ssh agent for `ssh idtap-csail`.
#   bash scripts/pull-fixtures.sh
# Add transcription ids as arguments to pull more.
set -euo pipefail

DEST="${IDTAP_FIXTURES:-$HOME/Documents/2026/MIT/projects/idtap/idtap-fixtures}"
HOST=idtap-csail
MEDIA=/data/hai-res/idtap/media
DEFAULT_TIDS=(645ff354deeaf2d1e33b3c44 63445d13dc8b9023a09747a6)
TIDS=("${@:-${DEFAULT_TIDS[@]}}")

mkdir -p "$DEST/transcriptions" "$DEST/ragas" "$DEST/recordings" "$DEST/media"

# mongoexport emits extended JSON ({$oid}, {$date}); the API emits plain strings. Normalise to
# the API shape so fixtures look like what the app will receive.
normalise() {
python3 - "$@" <<'EOF'
import json, sys
def fix(v):
    if isinstance(v, dict):
        if set(v.keys()) == {"$oid"}: return v["$oid"]
        if set(v.keys()) == {"$date"}:
            d = v["$date"]
            return d if isinstance(d, str) else d.get("$numberLong", d)
        return {k: fix(x) for k, x in v.items()}
    if isinstance(v, list): return [fix(x) for x in v]
    return v
docs = json.load(sys.stdin)
doc = docs[0] if isinstance(docs, list) else docs
json.dump(fix(doc), open(sys.argv[1], "w"), ensure_ascii=False)
EOF
}

export_one() { # collection, mongo query
  ssh "$HOST" "mongoexport --quiet --host=127.0.0.1 --db=swara --collection=$1 --query='$2' --jsonArray"
}

for t in "${TIDS[@]}"; do
  echo "== transcription $t"
  export_one transcriptions "{\"_id\":{\"\$oid\":\"$t\"}}" | normalise "$DEST/transcriptions/$t.json"
  aid=$(python3 -c "import json;print(json.load(open('$DEST/transcriptions/$t.json')).get('audioID') or '')")
  raga=$(python3 -c "import json;print(json.load(open('$DEST/transcriptions/$t.json'))['raga']['name'])")
  echo "   raga=$raga audioID=${aid:-none}"
  export_one ragas "{\"name\":\"$raga\"}" | normalise "$DEST/ragas/$raga.json"
  if [ -n "$aid" ]; then
    export_one audioRecordings "{\"_id\":{\"\$oid\":\"$aid\"}}" | normalise "$DEST/recordings/$aid.json"
    d="$DEST/media/$aid"; mkdir -p "$d"
    for f in "audio/opus/$aid.opus:audio.opus" "audio/mp3/$aid.mp3:audio.mp3" \
             "spec_data/$aid/spec_data.gz:spec_data.gz" "spec_data/$aid/spec_shape.json:spec_shape.json" \
             "melographs/$aid/melograph.json:melograph.json"; do
      src="${f%%:*}"; dst="${f##*:}"
      if [ ! -s "$d/$dst" ]; then
        echo "   scp $src"
        scp -q "$HOST:$MEDIA/$src" "$d/$dst" || echo "   (missing on box: $src)"
      fi
    done
  fi
done
echo "done → $DEST"
du -sh "$DEST"
