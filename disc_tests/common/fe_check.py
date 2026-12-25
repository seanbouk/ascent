"""Run fe.c's 68000 build (fe_check.sh) on the harness's Moira core for each exported camera
and compare its picture (filled by bm_model) with the Python model's (portal.FrontEnd + the
same conversion). Prints cycles per frame and the share of pixels that differ."""
import os, struct, subprocess, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'harness' / 'tools')); sys.path.insert(0, str(ROOT / 'harness' / 'bitmap' / 'tools'))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import portal as PT, bm_model as BM, check_flight as CF   # noqa
B = Path(sys.argv[1])
TOOL = os.path.expanduser('~/ascent-harness/bin/m68kcall')
L = PT.load_level()
lines = []
cams = [PT.Cam(c) for c in L['cameras']]
for c in cams:
    blob = struct.pack('>12h', *c.P, *c.R, *c.U, *c.F)
    lines.append(f'@70000={blob.hex()}')
    lines.append('!fill_test')
p = subprocess.run([TOOL, '--load-addr', '0x20000', '--profile', '--out', '30000:1800', '--out', '70040:c',
                    '--out', '50000:a000',
                    str(B / 'fe.bin'), str(B / 'fe.sym'), 'fe_test'], input='\n'.join(lines) + '\n',
                   capture_output=True, text=True)
if p.returncode:
    sys.exit('m68kcall failed: ' + p.stderr[-2000:])
res, fills = [], []
for k, ln in enumerate(p.stdout.splitlines()):
    head, tail = ln.split('|')
    r = (int(head.split()[0]), [bytes.fromhex(x) for x in tail.split()])
    (res if k % 2 == 0 else fills).append(r)
fdiff = fcyc = 0
tot = 0; bad = 0; px = 0; worst = 0
for fi, (c, (cyc, outs)) in enumerate(zip(cams, res)):
    d = outs[0]; n = struct.unpack_from('>H', d, 0)[0]; o = 2; polys = []
    for _ in range(n):
        col, m = d[o], d[o + 1]; o += 2
        polys.append((col, [struct.unpack_from('>hh', d, o + 4 * i) for i in range(m)])); o += 4 * m
    # WCLIP 0 lists are front to back and never overlap; 1 and 2 are already back to front
    rows = sum(((max(v[1] for v in pts) + 7) >> 4) - ((min(v[1] for v in pts) + 7) >> 4) for _, pts in polys)
    bm = BM.fill_polys(polys[::-1] if os.environ.get('WCLIP', '0') == '0' else polys, False)
    mine = [[(bm[y * BM.PITCH + (x >> 1)] >> (0 if x & 1 else 4)) & 15 for x in range(256)] for y in range(160)]
    fe = PT.FrontEnd(L, c).run()
    model = CF.bitmap_model(fe.polys)
    diff = sum(1 for y in range(160) for x in range(256) if mine[y][x] != model[y][x])
    st = struct.unpack('>6H', outs[1])
    fb = fills[fi][1][2]
    f2 = [[(fb[y * 256 + (x >> 1)] >> (0 if x & 1 else 4)) & 15 for x in range(256)] for y in range(160)]
    fd = sum(1 for y in range(160) for x in range(256) if f2[y][x] != model[y][x])
    fdiff += fd; fcyc += fills[fi][0]
    tot += cyc; bad += diff; px += 160 * 256; worst = max(worst, diff)
    print(f'frame {fi:2d}: {cyc:8,d} cycles {cyc / 12.5e3:6.1f} ms  polys {st[0]:3d} verts {st[1]:3d} boxes {st[2]:2d} '
          f'clips {st[3]:3d}/{st[4]:3d} frustum {st[5]:2d}  differ {100 * diff / 40960:5.2f}%  fill2 {fills[fi][0]:7,d} cyc, differs {100 * fd / 40960:5.2f}%')
print(f'fill2: mean {fcyc / len(res):,.0f} cycles ({fcyc / len(res) / 12.5e3:.1f} ms); its picture differs from '
      f'the model in {100 * fdiff / px:.2f}% of pixels')
print(f'mean {tot / len(res):,.0f} cycles ({tot / len(res) / 12.5e3:.1f} ms); pixels differing from the model '
      f'{100 * bad / px:.2f}% (worst frame {100 * worst / 40960:.2f}%)')
prof = {}
for ln in p.stderr.splitlines():
    parts = ln.split()
    if len(parts) == 3:
        prof[parts[1]] = int(parts[2])
for k in sorted(prof, key=lambda k: -prof[k])[:22]:
    print(f'   {k:<16}{prof[k] / len(res):>10,.0f}')
