#!/usr/bin/env bash
# Build back end B's kernels. Needs m68kcall from harness/build.sh. Run inside WSL.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/build"; mkdir -p "$OUT"
LD="$HERE/../kernels/link.ld"
WORK="${ASCENT_HARNESS_WORK:-$HOME/ascent-harness}"
[ -x "$WORK/bin/m68kcall" ] || bash "$HERE/../build.sh"
for v in paint:0:0 cover:1:0 tuned:0:1; do
    IFS=: read -r nm c t <<< "$v"; n=fill_$nm
    m68k-linux-gnu-as -m68000 --register-prefix-optional --defsym COVER=$c --defsym TUNED=$t -o "$OUT/$n.o" "$HERE/kernels/fill.s"
    m68k-linux-gnu-ld -T "$LD" -o "$OUT/$n.elf" "$OUT/$n.o"
    m68k-linux-gnu-objcopy -O binary "$OUT/$n.elf" "$OUT/$n.bin"
    m68k-linux-gnu-nm "$OUT/$n.elf" > "$OUT/$n.sym"
done
echo "built back end B kernels"
