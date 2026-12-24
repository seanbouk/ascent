#!/usr/bin/env bash
# Build the Moira core, the m68kcall tool and the 68000 kernels.
# Run inside WSL: bash harness/build.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${ASCENT_HARNESS_WORK:-$HOME/ascent-harness}"
MOIRA_REV=a029fe02f748ada12db04375f336a6c195825e0f
mkdir -p "$WORK" "$HERE/build"

# Moira is fetched at build time, pinned to a known commit (MIT licence).
if [ ! -d "$WORK/Moira" ]; then
    git clone -q https://github.com/dirkwhoffmann/Moira.git "$WORK/Moira"
fi
git -C "$WORK/Moira" checkout -q "$MOIRA_REV"
if [ ! -f "$WORK/moira-build/libmoira.a" ]; then
    cmake -S "$WORK/Moira/Moira" -B "$WORK/moira-build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_STANDARD=20 >/dev/null
    cmake --build "$WORK/moira-build" -j"$(nproc)" >/dev/null
fi

mkdir -p "$WORK/bin"
g++ -std=c++20 -O2 -I"$WORK/Moira/Moira" -Wno-unused-parameter \
    "$HERE/src/m68kcall.cpp" "$WORK/moira-build/libmoira.a" -o "$WORK/bin/m68kcall"

for k in "$HERE"/kernels/*.s; do
    n="$(basename "$k" .s)"
    m68k-linux-gnu-as -m68000 -o "$HERE/build/$n.o" "$k"
    m68k-linux-gnu-ld -T "$HERE/kernels/link.ld" -o "$HERE/build/$n.elf" "$HERE/build/$n.o"
    m68k-linux-gnu-objcopy -O binary "$HERE/build/$n.elf" "$HERE/build/$n.bin"
    m68k-linux-gnu-nm "$HERE/build/$n.elf" > "$HERE/build/$n.sym"
done
echo "built $WORK/bin/m68kcall and $(ls "$HERE"/kernels/*.s | wc -l) kernel file(s)"
