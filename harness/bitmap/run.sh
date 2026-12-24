#!/usr/bin/env bash
# Build and check back end B (bitmap filler). Run inside WSL from anywhere.
# Needs harness/build/full.json (python harness/tools/export_full.py on Windows).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
bash "$HERE/build.sh"
python3 "$HERE/tools/bm_check.py" "$@"
