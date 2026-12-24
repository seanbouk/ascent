#!/usr/bin/env bash
# Build everything and run both checks. Run inside WSL: bash harness/run.sh [m68kcall flags]
# The vector files come from the Windows side first (see README.md):
#   python harness/tools/export_vectors.py
#   python harness/tools/export_walks.py
#   python harness/tools/export_frames.py
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
bash "$HERE/build.sh"
for f in edge_vectors.csv walks.json frames.json; do
    [ -f "$HERE/build/$f" ] || { echo "missing harness/build/$f: run the export scripts first"; exit 1; }
done
echo; echo "== edge slot kernels =="; python3 "$HERE/tools/edge_check.py" "$@"
echo; echo "== extent() walks ==";   python3 "$HERE/tools/walk_check.py" "$@"
echo; echo "== whole-frame edge pass =="; python3 "$HERE/tools/frame_check.py"
