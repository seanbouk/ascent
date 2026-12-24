"""Run back end B's 68000 filler on every exported frame, check it bit for bit against the model,
and report cycles a frame by stage.

Run inside WSL: bash harness/bitmap/run.sh [--png DIR] [--wait START:END:N] [--portal FILE]
Inputs: harness/build/full.json (prototype frames) and harness/data/portal_level.json.
If harness/data has a per-frame polygon export from the portal front end, pass it with --polys.
"""
import argparse, json, os, subprocess, sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bm_model as M

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
BUILD = HERE / 'build'
TOOL = os.path.expanduser(os.environ.get('M68KCALL', '~/ascent-harness/bin/m68kcall'))
POLYS, BITMAP = 0x10000, 0x40000
STAGE = {'bm_frame': 'clear', 'poly_start': 'poly setup', 'row_loop': 'rows', 'row_next': 'rows',
         'edges': 'edge setup', 'edge_setup': 'edge setup', 'next_left': 'edge setup', 'next_right': 'edge setup',
         'edge_end': 'edge setup', 'poly_done': 'poly setup', 'poly_next': 'poly setup',
         'span': 'spans', 'fill_end': 'spans', 'tfill_end': 'spans', 'cov_long': 'spans', 'lmask_b': 'spans',
         'tables': '?', '?': '?'}


def run(kernel, frames_polys, waits):
    zero = BUILD / 'zero.bin'
    if not zero.exists():
        zero.write_bytes(bytes(M.PITCH * M.H))
    args = [TOOL, '--profile', '--reset-mem', '--mem', f'{zero}@{BITMAP:#x}',
            '--out', f'{BITMAP:x}:{M.PITCH * M.H:x}']
    for w in waits:
        args += ['--wait', w]
    args += [str(BUILD / f'{kernel}.bin'), str(BUILD / f'{kernel}.sym'), 'bm_frame']
    lines = [f'@{POLYS:x}=' + M.pack_polys(p).hex() for p in frames_polys]
    p = subprocess.run(args, input='\n'.join(lines) + '\n', capture_output=True, text=True, check=True)
    res = []
    for ln in p.stdout.splitlines():
        head, tail = ln.split('|')
        res.append((int(head.split()[0]) - 16, bytes.fromhex(tail.strip())))
    prof = {}
    for ln in p.stderr.splitlines():
        if ln.startswith('PROFILE'):
            _, name, c = ln.split()
            prof[STAGE.get(name, name)] = prof.get(STAGE.get(name, name), 0) + int(c)
    return res, prof


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--png', default=str(ROOT / 'private' / 'compare'))
    ap.add_argument('--wait', action='append', default=[])
    default_ex = ROOT / 'harness' / 'data' / 'portal_frames.json'
    ap.add_argument('--polys', default=str(default_ex) if default_ex.exists() else '',
                    help='per-frame polygon export from the portal front end (json); "" to skip')
    a = ap.parse_args()
    data = json.loads((ROOT / 'harness' / 'build' / 'full.json').read_text())
    frames = data['frames']
    portal = M.Portal()
    pst = {}
    sets = {
        'proto, painter (far to near)': ('fill_paint', [M.proto_polys(f, data['map'])[::-1] for f in frames], False),
        'proto, coverage (near to far)': ('fill_cover', [M.proto_polys(f, data['map']) for f in frames], True),
        'portal, painter': ('fill_paint', [portal.polys(i, pst) for i in range(len(frames))], False),
    }
    sets['proto, painter, tuned'] = ('fill_tuned', sets['proto, painter (far to near)'][1], False)
    sets['portal, painter, tuned'] = ('fill_tuned', sets['portal, painter'][1], False)
    if a.polys:
        ex = M.export_frames(a.polys)
        sets['portal export, painter'] = ('fill_paint', ex, False)
        sets['portal export, painter, tuned'] = ('fill_tuned', ex, False)
    pics = {}
    print(f'{len(frames)} frames, 256x160 4bpp, pitch {M.PITCH}. Moira, '
          + ('wait states ' + ' '.join(a.wait) if a.wait else 'zero wait states (assumed)') + ', 12.5MHz')
    print(f'portal stand-in: {pst.get("visits", 0) / len(frames):.1f} boxes visited a frame')
    for name, (kernel, fpolys, cover) in sets.items():
        res, prof = run(kernel, fpolys, a.wait)
        bad, st = 0, {}
        for i, (cyc, bm) in enumerate(res):
            ref = M.fill_polys(fpolys[i], cover, st)
            if bm != bytes(ref):
                bad += 1
                if bad == 1:
                    diff = [k for k in range(len(bm)) if bm[k] != ref[k]]
                    print(f'  MISMATCH frame {i}: {len(diff)} bytes, first at row {diff[0] // M.PITCH} byte {diff[0] % M.PITCH}')
            pics.setdefault(name, []).append(bm)
        n = len(res)
        cyc = [c for c, _ in res]
        avg = sum(cyc) / n
        npoly = sum(len(p) for p in fpolys) / n
        print(f'\n== {name}: {npoly:.0f} polygons, {st["edges"] / n:.0f} edges, {st["spans"] / n:.0f} spans, '
              f'{st["px"] / n:.0f} px drawn, {st["px_written"] / n:.0f} written; overdraw {st["px"] / n / (M.W * M.H):.3f}x of the screen a frame')
        print(f'   frames wrong vs model: {bad}/{n}')
        print(f'   cycles a frame: avg {avg:,.0f} ({avg / 12500:.1f} ms), worst {max(cyc):,} ({max(cyc) / 12500:.1f} ms), best {min(cyc):,}')
        for k, v in sorted(prof.items(), key=lambda t: -t[1]):
            print(f'     {k:<12} {v / n:>10,.0f}  {v / n / 12500:5.1f} ms  {100 * v / sum(prof.values()):4.1f}%')
        print(f'   per unit: {avg / max(1, st["px"] / n) * 1:.2f} cycles a drawn pixel, '
              f'{(prof.get("spans", 0) / n) / max(1, st["spans"] / n):.0f} a span, '
              f'{prof.get("edge setup", 0) / n / max(1, st["edges"] / n):.0f} an edge (setup)')
    if a.png:
        out = Path(a.png)
        out.mkdir(parents=True, exist_ok=True)
        for i in (0, 6, 12, 18):
            if i >= len(frames):
                continue
            keys = ['proto, painter (far to near)', 'portal, painter'] + \
                (['portal export, painter'] if 'portal export, painter' in pics else [])
            panels = [M.js_rows(frames[i]['fb'])] + [M.bm_rows(pics[k][i]) for k in keys]
            path = out / f'bitmap_frame{i:02d}.png'
            M.write_png(path, M.side_by_side(*panels))
            print('wrote', path)


if __name__ == '__main__':
    main()
