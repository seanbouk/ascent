#!/bin/bash
# Build the texture spike disc in WSL:
#   bash disc_tests/flight_tex/build_tex.sh [SAMPLE_N=0|4|8|16|32|64] [ADAPT=6] [FREEZE=vblanks]
# SAMPLE_N=0 (default) picks the lines between exact samples per wall (ADAPT sets how strictly);
# FREEZE flies the autopilot that many vblanks at boot and then holds the view (for comparisons).
#   -> build/flight_tex.iso and .cue
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
B="$HERE/out"
SAMPLE_N=0; EXTRA="-DSTRIP_SH=4 -DADAPT=6"
for a in "$@"; do case "$a" in SAMPLE_N=*) SAMPLE_N="${a#SAMPLE_N=}";; ADAPT=*|FREEZE=*|STRIP_SH=*|STRIP_MAX_SH=*|NOTIGHT=*|NOTRIM=*) EXTRA="$EXTRA -D$a";; esac; done
mkdir -p "$B" "$HERE/res"
python3 "$HERE/gen_tex.py" >/dev/null
CC="m68k-linux-gnu-gcc -m68000 -O2 -fomit-frame-pointer -ffreestanding -fno-builtin -nostdlib -DSAMPLE_N=$SAMPLE_N $EXTRA -I$B"
$CC -Wall -c "$HERE/tex.c" -o "$B/tex.o"
$CC -x assembler-with-cpp -c "$HERE/crt.s" -o "$B/crt.o"
m68k-linux-gnu-as -m68000 -o "$B/pts.o" "$HERE/pts.s"
m68k-linux-gnu-as -m68000 -o "$B/vtx.o" "$HERE/vtx.s"
$CC -x assembler-with-cpp -Wa,-I"$B" -c "$HERE/data.s" -o "$B/data.o"
m68k-linux-gnu-ld -T "$HERE/spx.ld" -o "$B/spx.elf" "$B/crt.o" "$B/tex.o" "$B/pts.o" "$B/vtx.o" "$B/data.o"
m68k-linux-gnu-objcopy -O binary "$B/spx.elf" "$HERE/res/spx.bin"
m68k-linux-gnu-nm -n "$B/spx.elf" > "$B/spx.sym"
SIZE=$(stat -c %s "$HERE/res/spx.bin")
echo "spx.bin: $SIZE bytes"
[ "$SIZE" -le 27000 ] || { echo "spx.bin too big for the 28KB SP"; exit 1; }
cp "$HERE/pad.inc" "$B/palette.inc" "$ROOT/disc/src/bootfont.inc" "$HERE/res/"
cd "$HERE"
make clean >/dev/null; make all
mkdir -p "$ROOT/build"
cp flighttx.iso "$ROOT/build/flight_tex.iso"
printf 'FILE "flight_tex.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n' > "$ROOT/build/flight_tex.cue"
echo "built build/flight_tex.iso (SAMPLE_N=$SAMPLE_N$EXTRA)"
