"""Sample a flight disc's sub CPU timings over an autopilot run (headless, WSL):
  python3 disc_tests/common/sample_flight.py bitmap|tiles [start] [end] [step]
Boots build/flight_<kind>.iso in Genesis Plus GX, dumps work RAM every `step` frames and reads
the readouts the vblank handler copies to 0xFFF0A0 (pad.inc). Reports per distinct image:
total sub CPU ms, front end ms, movement ms, and images per second over the run.
Emulator timing, not hardware."""
import os, subprocess, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
kind = sys.argv[1]
start, end, step = (int(x) for x in (sys.argv[2:5] + ['1300', '4300', '5'][len(sys.argv) - 2:]))
tmp = Path(tempfile.mkdtemp())
args = ['python3', str(ROOT / 'disc_tests/bitmap/tools/retro_run_ram.py'), '--core',
        os.path.expanduser('~/src/Genesis-Plus-GX/genesis_plus_gx_libretro.so'), '--system',
        os.path.expanduser('~/ascent-emu/system'), '--content', str(ROOT / f'build/flight_{kind}.iso'),
        '--frames', str(end), '--quiet']
for f in range(start, end + 1, step):
    args += ['--ram', f'{f}:{tmp}/{f}.ram']
subprocess.run(args, check=True, capture_output=True)
seen = {}
for f in range(start, end + 1, step):
    d = (tmp / f'{f}.ram').read_bytes()
    w = [int.from_bytes(d[0xF0A0 + 2 * k:0xF0A2 + 2 * k][::-1], 'big') for k in range(8)]
    seen.setdefault(w[0], w)
imgs = sorted(seen)
tot = [seen[i][1] for i in imgs]; fe = [seen[i][2] for i in imgs]; mv = [seen[i][4] for i in imgs]
q = lambda v, p: sorted(v)[int(p * (len(v) - 1))]
print(f'{kind}: {len(imgs)} images sampled, {(imgs[-1] - imgs[0]) * 50 / (end - start):.1f} images/s over frames {start}-{end}')
vbl = [max(1, seen[i][6]) for i in imgs]          # vblanks per sub CPU loop = this image's period
fps = [50 / v for v in vbl]
print(f'  images/s (50 / vblanks per image): mean {sum(fps) / len(fps):5.1f}  median {q(fps, .5):5.1f}  '
      f'worst 10% {q(fps, .1):5.1f}  worst {min(fps):5.1f}  best {max(fps):5.1f}')
wt = [seen[i][7] for i in imgs]
for name, v in (('sub CPU total ms', tot), ('front end ms', fe), ('movement ms', mv), ('rest (fill etc) ms', [a - b - c for a, b, c in zip(tot, fe, mv)]), ('bank-swap wait ms', wt)):
    print(f'  {name:<18} mean {sum(v) / len(v):6.1f}  median {q(v, .5):4d}  90% {q(v, .9):4d}  max {max(v):4d}  min {min(v):4d}')
