#!/usr/bin/env bash
# Build everything and run both checks. Run inside WSL: bash harness/run.sh [m68kcall flags]
# The vector files come from the Windows side first (see README.md):
#   python harness/tools/export_vectors.py
#   python harness/tools/export_walks.py
#   python harness/tools/export_frames.py
#   python harness/tools/export_full.py
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
bash "$HERE/build.sh"
for f in edge_vectors.csv walks.json frames.json full.json; do
    [ -f "$HERE/build/$f" ] || { echo "missing harness/build/$f: run the export scripts first"; exit 1; }
done
echo; echo "== edge slot kernels =="; python3 "$HERE/tools/edge_check.py" "$@"
echo; echo "== extent() walks ==";   python3 "$HERE/tools/walk_check.py" "$@"
echo; echo "== whole-frame edge pass =="; python3 "$HERE/tools/frame_check.py"
echo; echo "== whole pipeline (vis, line edges, tiles) =="; python3 "$HERE/tools/pipe_check.py" --views 32x20,28x16,32x16 --stages vis,lines,tiles --png "$HERE/../private/compare"
echo; echo "== portal world =="; python3 "$HERE/tools/portal_run.py" | tail -3; python3 "$HERE/tools/portal_check.py" --png x; python3 "$HERE/tools/portal_pics.py"
