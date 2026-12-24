#!/bin/bash
# Boot build/ascent.iso headless in Genesis Plus GX and save screenshots to private/shots.
# Usage (from Git Bash): MSYS_NO_PATHCONV=1 wsl -d Ubuntu-24.04 -u dev -- bash tools/shoot.sh [frames] [extra retro_run args]
# Needs ~/src/Genesis-Plus-GX/genesis_plus_gx_libretro.so and bios/ in the repo.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FRAMES="${1:-1500}"; shift || true
SYS="$HOME/ascent-emu/system"; mkdir -p "$SYS" "$ROOT/private/shots"
[ -f "$SYS/bios_CD_E.bin" ] || cp "$ROOT/bios/Mega-CD (E) - Model 1 v1.00 (1992).bin" "$SYS/bios_CD_E.bin"
python3 "$ROOT/tools/emu/retro_run.py" --core "$HOME/src/Genesis-Plus-GX/genesis_plus_gx_libretro.so" \
  --system "$SYS" --content "$ROOT/build/ascent.iso" --frames "$FRAMES" \
  --shot "$FRAMES:$ROOT/private/shots/last.png" --quiet "$@"
