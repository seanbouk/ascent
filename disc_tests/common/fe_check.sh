#!/bin/bash
# Build fe.c into a harness binary and check it against the Python model (WSL):
#   bash disc_tests/common/fe_check.sh [WCLIP]
set -euo pipefail
COMMON="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$COMMON/../.." && pwd)"
B="$COMMON/build/fe_check"; mkdir -p "$B"
python3 "$COMMON/gen_flight.py" >/dev/null
CC="m68k-linux-gnu-gcc -m68000 ${OPT:--O2} -fomit-frame-pointer -ffreestanding -fno-builtin -nostdlib -I$COMMON/build -DWCLIP=${1:-0} -DGUARD=${GUARD:-2}"
$CC -c "$COMMON/fe_test.c" -o "$B/fe_test.o"
$CC -c "$COMMON/fe.c" -o "$B/fe.o"
$CC -x assembler-with-cpp -Wa,-I"$COMMON/build" -c "$COMMON/data.s" -o "$B/data.o"
m68k-linux-gnu-as -m68000 --register-prefix-optional -o "$B/clipw.o" "$COMMON/clipw.s"
m68k-linux-gnu-as -m68000 --register-prefix-optional -o "$B/vtxa.o" "$COMMON/vtxa.s"
m68k-linux-gnu-as -m68000 --register-prefix-optional -o "$B/frusta.o" "$COMMON/frusta.s"
m68k-linux-gnu-as -m68000 --register-prefix-optional --defsym POLYS=0x30000 --defsym BITMAP=0x50000 \
    --defsym ROWBUF=0x60000 -o "$B/fill2.o" "$COMMON/fill2.s"
m68k-linux-gnu-ld -Ttext=0x20000 -e fe_test -o "$B/fe.elf" "$B/fe_test.o" "$B/fe.o" "$B/clipw.o" "$B/vtxa.o" "$B/frusta.o" "$B/data.o" "$B/fill2.o" 2>/dev/null
m68k-linux-gnu-objcopy -O binary "$B/fe.elf" "$B/fe.bin"
m68k-linux-gnu-nm -n "$B/fe.elf" > "$B/fe.sym"
python3 "$COMMON/fe_check.py" "$B"
