#!/bin/bash
# Boot build/flight_<kind>.iso headless and save screenshots:
#   bash disc_tests/common/shoot_flight.sh bitmap|tiles FRAME[,FRAME...] [extra retro_run args]
# -> private/shots/flight_<kind>_<frame>.png
set -euo pipefail
KIND="$1"; FRAMES="$2"; shift 2
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SYS="$HOME/ascent-emu/system"; mkdir -p "$SYS" "$ROOT/private/shots"
[ -f "$SYS/bios_CD_E.bin" ] || cp "$ROOT/bios/Mega-CD (E) - Model 1 v1.00 (1992).bin" "$SYS/bios_CD_E.bin"
ARGS=(); LAST=0
for f in ${FRAMES//,/ }; do ARGS+=(--shot "$f:$ROOT/private/shots/flight_${KIND}_$f.png"); [ "$f" -gt "$LAST" ] && LAST=$f; done
python3 "$ROOT/tools/emu/retro_run.py" --core "$HOME/src/Genesis-Plus-GX/genesis_plus_gx_libretro.so" \
  --system "$SYS" --content "$ROOT/build/flight_$KIND.iso" --frames "$LAST" --quiet "${ARGS[@]}" "$@"
