#!/bin/bash
# Build one flight spike disc in WSL:  bash disc_tests/common/build_flight.sh bitmap|tiles
#   -> build/flight_bitmap.iso/.cue or build/flight_tiles.iso/.cue
# The sub CPU program (spx.bin) is linked from crt.s, flight.c, data.s and the harness kernels
# (harness/kernels/portal.s relocated for the sub CPU's PRG-RAM; harness/bitmap/kernels/fill.s),
# then embedded in the disc's SP (sp.inc).
set -euo pipefail
KIND="${1:?bitmap or tiles}"
COMMON="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$COMMON/../.." && pwd)"
DISC="$ROOT/disc_tests/flight_$KIND"
B="$COMMON/build/$KIND"
mkdir -p "$B" "$DISC/res"
python3 "$COMMON/gen_flight.py" >/dev/null

# portal.s with its work areas moved clear of the sub CPU BIOS (0-0x5FFF) and the SP
python3 - "$ROOT/harness/kernels/portal.s" "$B/portal_fl.s" <<'EOF'
import re, sys
src = open(sys.argv[1]).read()
new = dict(FP=0x10000, BOXES=0x12000, QUADS=0x12200, VERTS=0x15000, VC=0x16000, POLYS=0x18000, OWN=0x1B000,
           EH=0x1B800, EV=0x1BC00, RECH=0x1C000, RECV=0x1C400, NTA=0x1C800, NTB=0x1D000, LUT=0x1E000)
for k, v in new.items():
    src, n = re.subn(r'(\.equ\s+%s,\s+)0x[0-9A-Fa-f]+' % k, r'\g<1>%#x' % v, src)
    assert n == 1, k
src, n = re.subn(r'lea\s+FP\.w,%a5', 'lea     FP,%a5', src)
assert n >= 1
open(sys.argv[2], 'w').write(src)
EOF

DEF=-DBITMAP; [ "$KIND" = tiles ] && DEF=-DTILES
CC="m68k-linux-gnu-gcc -m68000 -O2 -fomit-frame-pointer -ffreestanding -fno-builtin -nostdlib $DEF -I$COMMON/build"
# optional: WCLIP=0|1|2 (front end window clip: exact, rectangle, none), OLDFE=1 (harness front end)
EXTRA="-DWCLIP=${WCLIP:-0}"; [ -n "${OLDFE:-}" ] && EXTRA="$EXTRA -DOLDFE"
$CC $EXTRA -Wall -c "$COMMON/flight.c" -o "$B/flight.o"
$CC $EXTRA -Wall -c "$COMMON/fe.c" -o "$B/fe.o"
m68k-linux-gnu-as -m68000 --register-prefix-optional -o "$B/clipw.o" "$COMMON/clipw.s"
m68k-linux-gnu-as -m68000 --register-prefix-optional -o "$B/vtxa.o" "$COMMON/vtxa.s"
m68k-linux-gnu-as -m68000 --register-prefix-optional -o "$B/frusta.o" "$COMMON/frusta.s"
$CC $EXTRA -x assembler-with-cpp -Wa,--register-prefix-optional -Wa,-I"$COMMON/build" -c "$COMMON/crt.s" -o "$B/crt.o"
$CC -x assembler-with-cpp -Wa,-I"$COMMON/build" -c "$COMMON/data.s" -o "$B/data.o"
m68k-linux-gnu-as -m68000 -o "$B/portal.o" "$B/portal_fl.s"
OBJS="$B/crt.o $B/flight.o $B/data.o"
# the harness portal kernels: the tiles disc, or the bitmap disc built with OLDFE=1; else fe.c
if [ "$KIND" = tiles ] || [ -n "${OLDFE:-}" ]; then OBJS="$OBJS $B/portal.o"; else OBJS="$OBJS $B/fe.o $B/clipw.o $B/vtxa.o $B/frusta.o"; fi
if [ "$KIND" = bitmap ]; then
  m68k-linux-gnu-as -m68000 --register-prefix-optional --defsym COVER=0 --defsym TUNED=1 \
      --defsym BITMAP=0x0C0000 --defsym POLYS=0x30000 -o "$B/fill.o" "$COMMON/fill_bm.s"
  OBJS="$OBJS $B/fill.o"
fi
m68k-linux-gnu-ld -T "$COMMON/spx.ld" -o "$B/spx.elf" $OBJS
m68k-linux-gnu-objcopy -O binary "$B/spx.elf" "$DISC/res/spx.bin"
m68k-linux-gnu-nm -n "$B/spx.elf" > "$B/spx.sym"
SIZE=$(stat -c %s "$DISC/res/spx.bin")
echo "spx.bin: $SIZE bytes"
[ "$SIZE" -le 27000 ] || { echo "spx.bin too big for the 28KB SP"; exit 1; }

cp "$COMMON/pad.inc" "$COMMON/build/bm_palette.inc" "$COMMON/build/tile_palette.inc" "$ROOT/disc/src/bootfont.inc" "$DISC/res/"
cd "$DISC"
make clean >/dev/null; make all
mkdir -p "$ROOT/build"
ID=flightbm; [ "$KIND" = tiles ] && ID=flighttl
cp "$ID.iso" "$ROOT/build/flight_$KIND.iso"
printf 'FILE "flight_%s.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n' "$KIND" > "$ROOT/build/flight_$KIND.cue"
echo "built build/flight_$KIND.iso"
