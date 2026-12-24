#!/bin/bash
# Boot build/$NAME.iso headless and save screenshots to private/shots/${NAME}_*.png
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FRAMES="${1:-1800}"; NAME="${2:-bmtest}"
SYS="$HOME/ascent-emu/system"; mkdir -p "$SYS" "$ROOT/private/shots"
[ -f "$SYS/bios_CD_E.bin" ] || cp "$ROOT/bios/Mega-CD (E) - Model 1 v1.00 (1992).bin" "$SYS/bios_CD_E.bin"
python3 "$ROOT/tools/emu/retro_run.py" --core "$HOME/src/Genesis-Plus-GX/genesis_plus_gx_libretro.so" \
  --system "$SYS" --content "$ROOT/build/$NAME.iso" --frames "$FRAMES" --quiet \
  --shot "$((FRAMES-151)):$ROOT/private/shots/${NAME}_a.png" --shot "$((FRAMES-100)):$ROOT/private/shots/${NAME}_b.png" \
  --shot "$FRAMES:$ROOT/private/shots/${NAME}_c.png"
