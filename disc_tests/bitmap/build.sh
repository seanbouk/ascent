#!/bin/bash
# Build the bitmap transfer test disc in WSL:
#   MSYS_NO_PATHCONV=1 wsl -d Ubuntu-24.04 -u dev -- bash disc_tests/bitmap/build.sh
# Then run it headless: ... bash disc_tests/bitmap/shoot.sh [frames]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
cd "$HERE"
python3 make_res.py
# the harness filler as a position-independent blob, writing to the sub CPU's 1M bank
m68k-linux-gnu-as -m68000 --register-prefix-optional --defsym COVER=0 --defsym TUNED=1 \
    --defsym BITMAP=0x0C0000 --defsym POLYS=0x20000 -o build_fill.o "$ROOT/harness/bitmap/kernels/fill.s"
m68k-linux-gnu-ld -Ttext=0 -o build_fill.elf build_fill.o
m68k-linux-gnu-objcopy -O binary build_fill.elf res/fill.bin
rm -f build_fill.o build_fill.elf
make clean >/dev/null; make "$@" all
mkdir -p "$ROOT/build"
NAME=bmtest; for a in "$@"; do case "$a" in BORDER=1) NAME=${NAME}_border;; NORENDER=1) NAME=${NAME}_norender;; esac; done
cp bmtest.iso "$ROOT/build/$NAME.iso"
printf 'FILE "%s.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n' "$NAME" > "$ROOT/build/$NAME.cue"
echo "built build/$NAME.iso"
