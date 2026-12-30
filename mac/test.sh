#!/usr/bin/env bash
# Checks a kobodraw-reader on the Mac it runs on: it must read "hello" (letters
# from UJI Pen Characters, version 2, UCI, CC BY 4.0) and no words in a spiral.
#   mac/test.sh ./kobodraw-reader
set -euo pipefail
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/hello.excalidraw" <<'NOTE'
{"elements": [
    {"type": "freedraw", "x": 5, "y": 40, "points": [[0, 0], [-3, 5], [-5, 18], [-5, 38], [-4, 54], [-4, 62], [-3, 62], [2, 53], [10, 43], [16, 40], [19, 41], [24, 48], [25, 59], [25, 69], [25, 73], [25, 73], [26, 69], [27, 66]]},
    {"type": "freedraw", "x": 44, "y": 83, "points": [[0, 0], [4, 1], [12, -1], [21, -10], [24, -21], [20, -28], [12, -28], [3, -21], [-3, -8], [-5, 6], [-2, 17], [6, 23], [16, 24], [27, 21], [35, 14], [39, 9], [39, 7], [37, 7]]},
    {"type": "freedraw", "x": 91, "y": 117, "points": [[0, 0], [3, -5], [17, -20], [32, -47], [37, -74], [34, -83], [28, -77], [20, -51], [16, -25], [20, -4], [31, 4], [45, -2], [54, -11], [55, -12], [53, -10]]},
    {"type": "freedraw", "x": 153, "y": 117, "points": [[0, 0], [4, -5], [17, -20], [33, -47], [37, -74], [35, -83], [28, -77], [20, -51], [16, -25], [21, -4], [31, 4], [45, -2], [54, -11], [55, -12], [54, -10]]},
    {"type": "freedraw", "x": 234, "y": 68, "points": [[0, 0], [-3, -1], [-7, 2], [-13, 10], [-18, 21], [-17, 32], [-12, 40], [-3, 43], [8, 40], [15, 32], [16, 18], [8, 5], [-3, 2], [-14, 10], [-18, 25], [-17, 31]]}
]}
NOTE
python3 - "$tmp" <<'PY'
import json, math, sys
spiral = [[round(a * math.cos(a / 8), 1), round(a * math.sin(a / 8), 1)] for a in range(160)]
json.dump({"elements": [{"type": "freedraw", "x": 0, "y": 0, "points": spiral}]}, open(sys.argv[1] + "/spiral.excalidraw", "w"))
json.dump([{"note": f"{sys.argv[1]}/{n}.excalidraw", "drawing": "1", "out": f"{sys.argv[1]}/{n}.json"} for n in ("spiral", "hello")], open(sys.argv[1] + "/list", "w"))
PY
"$1" "$tmp/list"
cat "$tmp/hello.json" "$tmp/spiral.json"
echo
grep -qi '"text":"hello"' "$tmp/hello.json"
grep -q '"text":""' "$tmp/spiral.json"
