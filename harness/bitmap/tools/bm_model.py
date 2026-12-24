"""Back end B (flat-shaded bitmap): stand-in front ends and a bit-exact model of the 68000 filler.

Polygons are convex, in screen space, vertices in 12.4 fixed point (1/16 pixel), clockwise on
screen with y down, already clipped to the 256x160 view. The bitmap is 4bpp, linear, 256 bytes
a row (the layout the Mega CD's 1M Word RAM cell image view turns into VDP tiles; see
harness/bitmap/README.md). High nibble = left pixel.

Two stand-in front ends:
- proto: the prototype reuse pass's face list (every face it drew that frame), back-face culled,
  frustum clipped, sorted by face-centre distance. No occlusion, so this is a worst case.
- portal: harness/data/portal_level.json walked box to box through portals; each wall is clipped
  to the screen-space window of the portal chain that reaches it, so polygons never overlap.
"""
import json, math, struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
FOC = 152.0
W, H = 256, 160
PITCH = 256
NEAR = 0.05

LV = [0, 52, 87, 116, 144, 172, 206, 255]
PAL = [['001', '111', '211', '321', '431', '532', '642', '763'],
       ['001', '011', '012', '023', '133', '144', '255', '476'],
       ['001', '101', '201', '312', '412', '522', '633', '754'],
       ['000', '112', '334', '667', '711', '750', '777', '223']]
JS_RGB = [tuple(LV[int(ch)] for ch in c) for p in PAL for c in p]
# 16-colour bitmap palette: 0 unused, then 3 wall colours x 5 shades (from the 8-shade ramps)
SH5 = [0, 2, 4, 5, 7]
BM_RGB = [(0, 0, 0)] + [JS_RGB[p * 8 + SH5[k]] for p in range(3) for k in range(5)]
BIAS = [1, 1, 2, 0, .4, .4]


def colour_index(pal, shade8):
    k = min(4, int(shade8 * 4 / 7 + 0.5))
    return 1 + pal * 5 + k


def shade8(d, face):
    return int(math.floor(max(0, min(7, 7.5 - d * .42 - BIAS[face])) + 0.5))  # JS Math.round


# ------------------------------------------------------------------ camera, clip, project
class Cam:
    def __init__(s, fr):
        s.p, s.r, s.u, s.f = fr['p'], fr['r'], fr['u'], fr['f']

    def view(s, w):
        d = [w[i] - s.p[i] for i in range(3)]
        dot = lambda a: a[0] * d[0] + a[1] * d[1] + a[2] * d[2]
        return (dot(s.r), dot(s.u), dot(s.f))


# clip planes in view space: dot(plane, (x,y,z)) >= 0
PLANES = [(0, 0, 1, -NEAR), (FOC, 0, W / 2, 0), (-FOC, 0, W / 2, 0), (0, -FOC, H / 2, 0), (0, FOC, H / 2, 0)]


def clip3(poly):
    for a, b, c, k in PLANES:
        out = []
        n = len(poly)
        for i in range(n):
            p, q = poly[i], poly[(i + 1) % n]
            dp = a * p[0] + b * p[1] + c * p[2] + k
            dq = a * q[0] + b * q[1] + c * q[2] + k
            if dp >= 0:
                out.append(p)
            if (dp >= 0) != (dq >= 0):
                t = dp / (dp - dq)
                out.append(tuple(p[j] + (q[j] - p[j]) * t for j in range(3)))
        poly = out
        if len(poly) < 3:
            return []
    return poly


def project(v):
    x, y, z = v
    return (W / 2 + x * FOC / z, H / 2 - y * FOC / z)


def to_fixed(pts):
    out = []
    for x, y in pts:
        X = max(0, min(W * 16, int(round(x * 16))))
        Y = max(0, min(H * 16, int(round(y * 16))))
        if not out or out[-1] != (X, Y):
            out.append((X, Y))
    while len(out) > 1 and out[0] == out[-1]:
        out.pop()
    return out


def area2(pts):
    return sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1] for i in range(len(pts)))


def finish(pts):
    """Fixed-point polygon, clockwise on screen (y down), or None if empty."""
    if len(pts) < 3:
        return None
    a = area2(pts)
    if a == 0:
        return None
    if a < 0:
        pts = pts[::-1]
    return pts


# ------------------------------------------------------------------ front end: prototype faces
def face_quad(x, y, z, f):
    a = f >> 1
    b, c = (a + 1) % 3, (a + 2) % 3
    q = [x, y, z]
    out = []
    for db, dc in ((0, 0), (1, 0), (1, 1), (0, 1)):
        w = [0, 0, 0]
        w[a] = q[a] + (f & 1)
        w[b] = q[b] + db
        w[c] = q[c] + dc
        out.append(w)
    return out


def facing(p, x, y, z, f):
    a = f >> 1
    c = (x, y, z)[a]
    return p[a] > c + 1 if f & 1 else p[a] < c


def proto_polys(fr, mapdata, N=24):
    cam = Cam(fr)
    seen, polys = set(), []
    for e in fr['events']:
        if e[0] != 0:
            continue
        x, y, z, f = e[1:5]
        if (x, y, z, f) in seen:
            continue
        seen.add((x, y, z, f))
        if not facing(cam.p, x, y, z, f):
            continue
        a = f >> 1
        cen = [x + .5, y + .5, z + .5]
        cen[a] = (x, y, z)[a] + (f & 1)
        d = math.dist(cen, cam.p)
        pal = mapdata[x + N * (y + N * z)] - 1
        vp = clip3([cam.view(w) for w in face_quad(x, y, z, f)])
        pts = finish(to_fixed([project(v) for v in vp])) if vp else None
        if pts:
            polys.append((d, colour_index(pal, shade8(d, f)), pts))
    polys.sort(key=lambda t: t[0])  # near first
    return [(c, p) for _, c, p in polys]


# ------------------------------------------------------------------ front end: portal walk
def clip2(poly, win):
    """Clip screen polygon (float points) to convex window polygon (clockwise, y down)."""
    out = poly
    n = len(win)
    for i in range(n):
        if len(out) < 3:
            return []
        ax, ay = win[i]
        bx, by = win[(i + 1) % n]
        side = lambda p: (bx - ax) * (p[1] - ay) - (by - ay) * (p[0] - ax)  # >=0 inside for cw (y down)
        src, out = out, []
        for j in range(len(src)):
            p, q = src[j], src[(j + 1) % len(src)]
            sp, sq = side(p), side(q)
            if sp >= 0:
                out.append(p)
            if (sp >= 0) != (sq >= 0):
                t = sp / (sp - sq)
                out.append((p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t))
    return dedupe(out)


def dedupe(pts, eps=1e-6):
    """Drop near-duplicate neighbours: a near-zero edge has a meaningless direction."""
    out = []
    for p in pts:
        if not out or abs(p[0] - out[-1][0]) > eps or abs(p[1] - out[-1][1]) > eps:
            out.append(p)
    while len(out) > 1 and abs(out[0][0] - out[-1][0]) <= eps and abs(out[0][1] - out[-1][1]) <= eps:
        out.pop()
    return out if len(out) >= 3 else []


def cw(pts):
    a = sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1] for i in range(len(pts)))
    return pts if a > 0 else pts[::-1]


class Portal:
    def __init__(s, path=ROOT / 'harness' / 'data' / 'portal_level.json'):
        d = json.loads(Path(path).read_text())
        s.boxes, s.verts, s.quads, s.cams = d['boxes'], d['vertices'], d['quads'], d['cameras']
        s.by_box = {}
        for q in s.quads:
            s.by_box.setdefault(q['box'], []).append(q)

    def box_of(s, p):
        for i, b in enumerate(s.boxes):
            if all(b[k] <= p[k] < b[k + 3] for k in range(3)):
                return i
        return None

    def polys(s, ci, stats=None):
        cam = Cam(s.cams[ci])
        start = s.box_of(cam.p)
        screen = [(0, 0), (W, 0), (W, H), (0, H)]
        out = []
        visits = 0

        def screen_poly(q):
            vp = clip3([cam.view(s.verts[v]) for v in q['verts']])
            if not vp:
                return []
            sp = dedupe([project(v) for v in vp])
            return cw(sp) if sp else []

        def walk(bi, win, depth):
            nonlocal visits
            visits += 1
            for q in s.by_box.get(bi, []):
                # facing: normal points into the box; camera must be on the inside side of the plane
                a = q['axis']
                if (cam.p[a] - q['plane']) * q['normal'] <= 0:
                    continue
                sp = screen_poly(q)
                if not sp:
                    continue
                cp = clip2(sp, win)
                if not cp:
                    continue
                if q['kind'] == 'portal':
                    if depth < 24:
                        walk(q['to'], cw(cp), depth + 1)
                else:
                    cen = [0, 0, 0]
                    for v in q['verts']:
                        for k in range(3):
                            cen[k] += s.verts[v][k] / 4
                    d = math.dist(cen, cam.p)
                    face = a * 2 + (1 if q['normal'] < 0 else 0)
                    pts = finish(to_fixed(cp))
                    if pts:
                        out.append((colour_index(q['colour'] - 1, shade8(d, face)), pts))
        if start is not None:
            walk(start, screen, 0)
        if stats is not None:
            stats['visits'] = stats.get('visits', 0) + visits
        return out  # front to back by construction


# ------------------------------------------------------------------ the integer filler (model)
def divs(a, b):
    """68000 DIVS: 32/16 signed, truncating; returns None on overflow."""
    q = abs(a) // abs(b)
    if (a < 0) != (b < 0):
        q = -q
    if q < -32768 or q > 32767:
        return None
    return q


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


def edge_setup(x0, y0, x1, y1):
    rs = (y0 + 7) >> 4
    re = (y1 + 7) >> 4
    cnt = re - rs
    if cnt <= 0:
        return cnt, 0, 0
    dy, dx = y1 - y0, x1 - x0
    yfrac = rs * 16 + 8 - y0
    s88 = divs(dx << 8, dy)
    if s88 is not None:
        slope = s88 << 8
        acc = (x0 << 12) + ((s88 * yfrac) << 4)
    else:
        q = divs(dx * yfrac, dy)
        acc = (x0 + q) << 12
        s124 = divs(dx << 4, dy)
        slope = 0 if s124 is None else s124 << 12
    return cnt, acc, slope


def fill_polys(polys, cover, stats=None):
    bm = bytearray(PITCH * H)
    cov = bytearray(32 * H) if cover else None
    st = dict(rows=0, spans=0, px=0, px_written=0, edges=0)
    for col, pts in polys:
        n = len(pts)
        top = min(range(n), key=lambda i: (pts[i][1], i))
        bot = max(range(n), key=lambda i: (pts[i][1], -i))
        r = (pts[top][1] + 7) >> 4
        chain = {}

        def advance(side, idx):
            # returns (new idx, cnt, acc, slope) or None when the bottom is reached
            while True:
                if idx == bot:
                    return None
                nxt = (idx + 1) % n if side == 'R' else (idx - 1) % n
                st['edges'] += 1
                cnt, acc, slope = edge_setup(*pts[idx], *pts[nxt])
                idx = nxt
                if cnt > 0:
                    return idx, cnt, acc, slope
        L = advance('L', top)
        if L is None:
            continue
        R = advance('R', top)
        iL, cL, aL, sL = L
        iR, cR, aR, sR = R
        while True:
            pl = s16((aL + 0x7FFF) >> 16)
            pr = s16((aR + 0x7FFF) >> 16)
            st['rows'] += 1
            pl = max(pl, 0)
            pr = min(pr, W)
            if pl < pr:
                st['spans'] += 1
                st['px'] += pr - pl
                base = r * PITCH
                for x in range(pl, pr):
                    if cover:
                        ci = r * 32 + (x >> 3)
                        bit = 0x80 >> (x & 7)
                        if cov[ci] & bit:
                            continue
                        cov[ci] |= bit
                    st['px_written'] += 1
                    b = base + (x >> 1)
                    bm[b] = (bm[b] & 0x0F) | (col << 4) if x & 1 == 0 else (bm[b] & 0xF0) | col
            aL += sL
            aR += sR
            r += 1
            cL -= 1
            if cL == 0:
                L = advance('L', iL)
                if L is None:
                    break
                iL, cL, aL, sL = L
            cR -= 1
            if cR == 0:
                R = advance('R', iR)
                if R is None:
                    break
                iR, cR, aR, sR = R
    if stats is not None:
        for k, v in st.items():
            stats[k] = stats.get(k, 0) + v
    return bm


def pack_polys(polys):
    out = bytearray(struct.pack('>H', len(polys)))
    for col, pts in polys:
        out += struct.pack('>BB', col, len(pts))
        for x, y in pts:
            out += struct.pack('>hh', x, y)
    if len(out) & 1:
        out += b'\0'
    return bytes(out)


# ------------------------------------------------------------------ pictures
def bm_rows(bm, scale=2):
    rows = []
    for y in range(H):
        row = []
        for x in range(W):
            b = bm[y * PITCH + (x >> 1)]
            c = b >> 4 if x & 1 == 0 else b & 15
            row.extend(BM_RGB[c] * scale)
        rows += [row] * scale
    return rows


def js_rows(fb, scale=2):
    rows = []
    for y in range(H):
        row = []
        for x in range(W):
            row.extend(JS_RGB[fb[(16 + y) * 288 + 16 + x] & 31] * scale)
        rows += [row] * scale
    return rows


def write_png(path, rows):
    import zlib
    h, w = len(rows), len(rows[0]) // 3
    raw = b''.join(b'\0' + bytes(r) for r in rows)
    ch = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    Path(path).write_bytes(b'\x89PNG\r\n\x1a\n' + ch(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
                           + ch(b'IDAT', zlib.compress(raw, 9)) + ch(b'IEND', b''))


def side_by_side(*panels, gap=8):
    out = []
    for y in range(len(panels[0])):
        row = []
        for i, p in enumerate(panels):
            if i:
                row += [24, 24, 24] * gap
            row += p[y]
        out.append(row)
    return out


# ------------------------------------------------------------------ the portal front end's export
def export_frames(path=ROOT / 'harness' / 'data' / 'portal_frames.json'):
    """harness/data/portal_frames.json -> per frame, polygons back to front (painter's order),
    clipped to the 256x160 view. The export is in 1/16 px of the 288x192 render space."""
    d = json.loads(Path(path).read_text())
    screen = [(0, 0), (W, 0), (W, H), (0, H)]
    out = []
    for fr in d['frames']:
        polys = []
        for p in sorted(fr['polygons'], key=lambda q: q['order']):
            pts = [((x - 256) / 16, (y - 256) / 16) for x, y in p['verts']]
            pts = dedupe(pts)
            if not pts:
                continue
            cp = clip2(cw(pts), screen)
            fp = finish(to_fixed(cp)) if cp else None
            if fp:
                polys.append((colour_index(p['colour'] - 1, p['shade']), fp))
        out.append(polys[::-1])
    return out
