"""Check flight disc screenshots against the Python models at the same camera.

The discs' main CPU copies the camera of the image on screen to work RAM 0xFFF040
(marker 'CA', then the front end's FP block: P[3] FRAME R[3] U[3] F[3] NBOX). Dump work RAM
and a screenshot on the same frame (disc_tests/bitmap/tools/retro_run_ram.py --ram/--shot),
then:  python3 disc_tests/common/check_flight.py bitmap|tiles shot.png ramN-1.bin,ramN.bin [out.png]
Model: harness/tools/portal.py FrontEnd, then
  bitmap: the disc's conversion (back to front, clip to 256x160) and bm_model.fill_polys
  tiles:  portal.BackEnd + tiles2 + pipeline.nt_words/render_nt
Prints the share of image pixels whose colour differs (text rows excluded) and writes a
side-by-side PNG (disc | model | differences in red).
"""
import struct, sys, zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'harness' / 'tools'))
sys.path.insert(0, str(ROOT / 'harness' / 'bitmap' / 'tools'))
import portal as PT      # noqa: E402
import pipeline as PL    # noqa: E402
import bm_model as BM    # noqa: E402


def read_png(p):
    d = open(p, 'rb').read(); i = 8; idat = b''
    while i < len(d):
        n = struct.unpack('>I', d[i:i + 4])[0]; t = d[i + 4:i + 8]; c = d[i + 8:i + 8 + n]
        if t == b'IHDR':
            w, h = struct.unpack('>II', c[:8])
        if t == b'IDAT':
            idat += c
        i += 12 + n
    raw = zlib.decompress(idat)
    return w, h, [[tuple(raw[y * (w * 3 + 1) + 1 + x * 3:y * (w * 3 + 1) + 4 + x * 3]) for x in range(w)] for y in range(h)]


def camera(ram):
    o = 0xF040
    w = [struct.unpack('<h', ram[o + 2 * k:o + 2 * k + 2])[0] for k in range(15)]   # byte-swapped words
    assert w[0] == 0x4341, hex(w[0] & 0xffff)
    c = type('C', (), {})()
    c.P, c.R, c.U, c.F = w[1:4], w[5:8], w[8:11], w[11:14]
    return c


def bitmap_model(polys):
    screen = [(0, 0), (BM.W, 0), (BM.W, BM.H), (0, BM.H)]
    out = []
    for p in polys:
        pts = BM.dedupe([((x - 256) / 16, (y - 256) / 16) for x, y in p['verts']])
        if not pts:
            continue
        cp = BM.clip2(BM.cw(pts), screen)
        fp = BM.finish(BM.to_fixed(cp)) if cp else None
        if fp:
            out.append((BM.colour_index(p['colour'] - 1, p['shade']), fp))
    bm = BM.fill_polys(out[::-1], False)
    return [[(bm[y * BM.PITCH + (x >> 1)] >> (0 if x & 1 else 4)) & 15 for x in range(256)] for y in range(160)]


def tiles_model(polys):
    be = PT.BackEnd(polys).run()
    tl, _ = PT.tiles2(be, polys)
    lut, canon = PL.build_lut()
    fb = PL.render_nt(PL.nt_words(tl, lut), canon)
    return [[fb[(16 + y) * 288 + 16 + x] for x in range(256)] for y in range(160)]


def main():
    kind, shot, ram = sys.argv[1:4]
    L = PT.load_level()
    w, h, img = read_png(shot)
    disc = img[32:192]
    # the flip can land in the vblank after the screenshot's picture was drawn, so give the
    # dumps from frame N-1 and N (comma-separated) and the closer match is used
    results = [compare(kind, L, camera(open(r, 'rb').read()), disc) for r in ram.split(',')]
    cam, fe, bad, tot, rows = min(results, key=lambda r: r[2])
    print(f"camera P {cam.P}  F {cam.F}: {len(fe.polys)} polygons; {100 * bad / tot:.2f}% of image pixels differ "
          f"from the model")
    if len(sys.argv) > 4:
        out = []
        for y in range(160):
            r = []
            for k in range(3):
                for x in range(256):
                    r += rows[y][x][k]
                r += [0, 0, 0] * 6
            out.append(r)
        BM.write_png(sys.argv[4], out)


def compare(kind, L, cam, disc):
    fe = PT.FrontEnd(L, cam).run()
    model = bitmap_model(fe.polys) if kind == 'bitmap' else tiles_model(fe.polys)
    # map model colour index -> disc RGB by majority, then count disagreements
    votes = {}
    skip = set(range(0, 8)) | set(range(144, 152)) if kind == 'bitmap' else set()
    for y in range(160):
        if y in skip:
            continue
        for x in range(256):
            votes.setdefault(model[y][x], {}).setdefault(disc[y][x], 0)
            votes[model[y][x]][disc[y][x]] += 1
    best = {k: max(v, key=v.get) for k, v in votes.items()}
    bad = tot = 0
    rows = []
    for y in range(160):
        row = []
        for x in range(256):
            m = best.get(model[y][x], (0, 0, 0))
            d = disc[y][x]
            diff = y not in skip and d != m
            if y not in skip:
                tot += 1; bad += diff
            row.append((d, m, (255, 0, 0) if diff else (40, 40, 40)))
        rows.append(row)
    return cam, fe, bad, tot, rows

if __name__ == '__main__':
    main()
