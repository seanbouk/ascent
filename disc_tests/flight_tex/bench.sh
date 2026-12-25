#!/bin/bash
# Profile the texture spike's front end and trace building on the harness's Moira core (WSL):
#   bash disc_tests/flight_tex/bench.sh [SAMPLE_N=16]
# Builds tex.c with -DBENCH -fno-inline (one code region per function), runs bench() for a
# set of autopilot times and prints cycles per call and cycles per function.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
B="$HERE/out/bench"; mkdir -p "$B"
N=0; AD=6; ST=4; for a in "$@"; do case "$a" in SAMPLE_N=*) N="${a#SAMPLE_N=}";; ADAPT=*) AD="${a#ADAPT=}";; STRIP_SH=*) ST="${a#STRIP_SH=}";; esac; done
python3 "$HERE/gen_tex.py" >/dev/null
CC="m68k-linux-gnu-gcc -m68000 -O2 -fomit-frame-pointer -ffreestanding -fno-builtin -nostdlib -DBENCH -DSAMPLE_N=$N -DADAPT=$AD -DSTRIP_SH=$ST -I$HERE/out"
$CC -w -c "$HERE/tex.c" -o "$B/tex.o"
$CC -x assembler-with-cpp -Wa,-I"$HERE/out" -c "$HERE/data.s" -o "$B/data.o"
cat > "$B/entry.s" <<'EOS'
        .text
        .globl  _entry
_entry: move.l  %d0,-(%sp)
        jsr     bench
        addq.l  #4,%sp
        rts
        .globl  ticks
ticks:  moveq   #0,%d0
        rts
        .globl  clear_image
clear_image: rts
EOS
# emit_lines from crt.s
python3 - "$HERE/crt.s" "$B/emit.s" <<'EOP'
import sys
s = open(sys.argv[1]).read()
a = s.index('        .globl  emit_lines'); b = s.index('        .bss')
open(sys.argv[2], 'w').write('        .text\n' + s[a:b])
EOP
$CC -x assembler-with-cpp -c "$B/entry.s" -o "$B/entry.o"
$CC -x assembler-with-cpp -c "$B/emit.s" -o "$B/emit.o"
m68k-linux-gnu-as -m68000 -o "$B/pts.o" "$HERE/pts.s"
m68k-linux-gnu-as -m68000 -o "$B/vtx.o" "$HERE/vtx.s"
cat > "$B/bench.ld" <<'EOL'
OUTPUT_FORMAT("elf32-m68k")
ENTRY(_entry)
SECTIONS { . = 0x1000; .text : { *(.text*) *(.rodata*) } .data : { *(.data*) } .bss : { *(.bss*) *(COMMON) } }
EOL
m68k-linux-gnu-ld -T "$B/bench.ld" -o "$B/bench.elf" "$B/entry.o" "$B/tex.o" "$B/emit.o" "$B/pts.o" "$B/vtx.o" "$B/data.o" 2>/dev/null
m68k-linux-gnu-objcopy -O binary "$B/bench.elf" "$B/bench.bin"
m68k-linux-gnu-nm -n "$B/bench.elf" > "$B/bench.sym"
: > "$B/calls.txt"
for v in 300 700 1100 1500 1900 2300 2700 3100 3500 3900; do printf '%x\n' $v >> "$B/calls.txt"; done
M68K="$HOME/ascent-harness/bin/m68kcall"
[ -x "$M68K" ] || M68K="$(ls $HOME/ascent-harness/*/m68kcall 2>/dev/null | head -1)"
"$M68K" --profile "$B/bench.bin" "$B/bench.sym" _entry < "$B/calls.txt" > "$B/results.txt" 2> "$B/profile.txt"
echo "walls drawn / exact samples per call: $(awk '{v=strtonum("0x"$3); printf "%d/%d ", v%65536, int(v/65536)}' "$B/results.txt")"
python3 - "$B/profile.txt" <<'EOP'
import sys, re
rows = []
for line in open(sys.argv[1]):
    m = re.match(r'PROFILE\s+(\S+)\s+(\d+)', line)
    if m: rows.append((m.group(1), int(m.group(2))))
skip = {'move', 'step', 'clear_at', 'box_at', 'in_box', 'rot', 'normalise', 'orthonormalise', 'isqrt32', 'dot14', 'clamp', '_entry', 'bench'}
calls = 10
keep = [(n, c) for n, c in rows if n.split('.')[0] not in skip]
tot = sum(c for _, c in keep)
print(f'front end + trace, per frame: {tot / calls:,.0f} cycles ({tot / calls / 12500:.1f} ms at 12.5MHz)')
for n, c in sorted(keep, key=lambda r: -r[1])[:16]:
    print(f'  {n:<16} {c / calls:>10,.0f} cycles  {c / calls / 12500:5.1f} ms')
EOP
