"""Sample the texture spike's sub CPU timings over an autopilot run (headless, WSL):
  python3 disc_tests/flight_tex/sample_tex.py [iso] [start] [end] [step]
Boots the disc (default build/flight_tex.iso) in Genesis Plus GX, dumps work RAM every `step`
frames and reads the readouts the vblank handler copies to 0xFFF0A0 (pad.inc) and the image's
stats block the main CPU copies to 0xFFF000. Emulator timing, not hardware."""
import os, subprocess, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
iso = sys.argv[1] if len(sys.argv) > 1 else str(ROOT / 'build/flight_tex.iso')
start, end, step = (int(x) for x in (sys.argv[2:5] + ['1500', '4500', '5'][len(sys.argv[2:5]):]))
tmp = Path(tempfile.mkdtemp())
args = ['python3', str(ROOT / 'disc_tests/bitmap/tools/retro_run_ram.py'), '--core',
        os.path.expanduser('~/src/Genesis-Plus-GX/genesis_plus_gx_libretro.so'), '--system',
        os.path.expanduser('~/ascent-emu/system'), '--content', iso, '--frames', str(end), '--quiet']
for f in range(start, end + 1, step):
    args += ['--ram', f'{f}:{tmp}/{f}.ram']
subprocess.run(args, check=True, capture_output=True)


def words(d, base, n):
    out = []
    for k in range(n):
        v = int.from_bytes(d[base + 2 * k:base + 2 * k + 2][::-1], 'big')
        out.append(v - 65536 if v >= 32768 else v)
    return out


seen = {}
for f in range(start, end + 1, step):
    d = (tmp / f'{f}.ram').read_bytes()
    w = words(d, 0xF0A0, 8)          # image, total, fe, autopilot, movement, asic wait, vblanks, trace
    c = words(d, 0xF000, 24)         # camera block of the image on screen
    seen.setdefault(w[0], (w, c))
imgs = sorted(seen)[1:]
q = lambda v, p: sorted(v)[int(p * (len(v) - 1))]
fps = [50 / max(1, seen[i][0][6]) for i in imgs]
print(f'{len(imgs)} images sampled, {(imgs[-1] - imgs[0]) * 50 / (end - start):.1f} images/s over frames {start}-{end}')
print(f'  images/s (50 / vblanks per loop): mean {sum(fps) / len(fps):5.1f}  median {q(fps, .5):5.1f}  '
      f'worst 10% {q(fps, .1):5.1f}  worst {min(fps):5.1f}')
cols = [('sub CPU loop ms', 1), ('movement ms', 4), ('front end ms', 2), ('trace ms', 7), ('ASIC wait ms', 5)]
for name, k in cols:
    v = [seen[i][0][k] for i in imgs]
    print(f'  {name:<18} mean {sum(v) / len(v):6.1f}  median {q(v, .5):4d}  90% {q(v, .9):4d}  max {max(v):4d}')
# the stats block belongs to the image on screen (an earlier image than the readouts): fine for averages
for name, k in [('walls drawn', 14), ('trace lines', 15), ('exact samples', 16), ('waited for main ms', 17), ('clear ms', 18), ('boxes visited', 20), ('faces tested', 21), ('walls culled', 22), ('ASIC jobs', 23)]:
    v = [seen[i][1][k] for i in imgs]
    print(f'  {name:<18} mean {sum(v) / len(v):6.1f}  median {q(v, .5):4d}  90% {q(v, .9):4d}  max {max(v):4d}')
