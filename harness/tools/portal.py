"""Integer model of the portal renderer, stage by stage (the 68000 kernels in
kernels/portal.s are checked against this bit for bit).

  FrontEnd  portal traversal from the camera's box; vertices projected once a
            frame (camera transform, then one reciprocal); polygons clipped to
            a guard-band frustum in camera space and to the portal window (a
            convex screen polygon) in screen space; visible wall quads emitted
            front to back as screen polygons with a shade and a surface id
  BackEnd   polygons -> tile output: each corner is owned by the first (nearest)
            polygon that covers it; polygon edges are stepped across the tile
            grid with adds (exact integer DDA) to find side crossings
  tiles2    tile emission; the split comes from a 16-entry table on which
            corners show the nearest surface (no split search)

Screen units: 1/16 pixel in the 288x192 render space; corner (i,j) is at
(128i, 128j).
"""
import json, math
from pathlib import Path
import pipeline as PL

ROOT = Path(__file__).resolve().parents[2]
ZNEAR = 209715                 # 0.05 in s9.22
GUARD_SHIFT = 2                # guard band: |x|, |y| <= 4z (keeps screen deltas in 16 bits)
WIN_FULL = [(-64, -64), (4672, -64), (4672, 3136), (-64, 3136)]   # clockwise, y down; half a tile past the corners
MAXDEPTH = 12


def load_level():
    L = json.loads((ROOT / "harness" / "data" / "portal_level.json").read_text())
    for qi, q in enumerate(L["quads"]):
        q["index"] = qi
        q["face"] = 2 * q["axis"] + (1 if q["normal"] > 0 else 0)
    L["box_quads"] = [[q for q in L["quads"] if q["box"] == b] for b in range(len(L["boxes"]))]
    return L


def q14(x):
    return max(-32768, min(32767, round(x * 16384)))


class Cam:
    def __init__(self, c):
        self.P = [round(v * 256) for v in c["p"]]
        self.R, self.U, self.F = [q14(v) for v in c["r"]], [q14(v) for v in c["u"]], [q14(v) for v in c["f"]]


def recip_project(c, m, n):
    """Screen offset (1/16 px) of camera coordinate c (s9.22) given the
    normalised depth m (15 bits) and exponent n: one MULU, shifts."""
    recip = 0x3FFFFFFF // m
    t = abs(c) >> 14
    u = (t * 2432) >> 10
    off = (u * recip) >> (14 + n)
    return -off if c < 0 else off


def normalise(zc):
    m, n = zc >> 8, 0
    while m >= 32768:
        m >>= 1; n += 1
    while m < 16384:
        m <<= 1; n -= 1
    return m, n


def project(x, y, z):
    m, n = normalise(z)
    return (2304 + recip_project(x, m, n), 1536 - recip_project(y, m, n))


def cross2(a, b, p):
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])


def frac15(dp, dq):
    """t = dp / (dp - dq) as a 15-bit fraction, both reduced to 15 bits first."""
    num, den = abs(dp), abs(dp - dq)
    while den >= 32768:
        num >>= 1; den >>= 1
    return min(32767, (num << 15) // max(1, den))


class FrontEnd:
    def __init__(self, L, cam):
        self.L, self.cam = L, cam
        self.vc = {}
        self.polys = []
        self.st = dict(verts=0, quads_tested=0, quads_facing=0, frustum_clipped=0, frustum_culled=0,
                       window_clips=0, emitted=0, portals=0, boxes=0, clip_divides=0, verts_projected=0)

    def camcoords(self, vi):
        v = self.vc.get(vi)
        if v:
            return v
        self.st["verts"] += 1
        X, Y, Z = self.L["vertices"][vi]
        w = [X * 256 - self.cam.P[0], Y * 256 - self.cam.P[1], Z * 256 - self.cam.P[2]]
        xc = sum(w[k] * self.cam.R[k] for k in range(3))
        yc = sum(w[k] * self.cam.U[k] for k in range(3))
        zc = sum(w[k] * self.cam.F[k] for k in range(3))
        oc = 0
        if zc < ZNEAR:
            oc |= 1
        g = zc << GUARD_SHIFT
        if xc > g: oc |= 2
        if -xc > g: oc |= 4
        if yc > g: oc |= 8
        if -yc > g: oc |= 16
        scr = None
        if not oc:
            self.st["verts_projected"] += 1
            scr = project(xc, yc, zc)
        v = (xc, yc, zc, oc, scr)
        self.vc[vi] = v
        return v

    def frustum_clip(self, pts):
        """Sutherland-Hodgman in camera space against near and the guard planes."""
        planes = [lambda p: p[2] - ZNEAR,
                  lambda p: (p[2] << GUARD_SHIFT) - p[0], lambda p: (p[2] << GUARD_SHIFT) + p[0],
                  lambda p: (p[2] << GUARD_SHIFT) - p[1], lambda p: (p[2] << GUARD_SHIFT) + p[1]]
        for f in planes:
            out = []
            for k in range(len(pts)):
                p, q = pts[k], pts[(k + 1) % len(pts)]
                dp, dq = f(p), f(q)
                if dp >= 0:
                    out.append(p)
                if (dp >= 0) != (dq >= 0):
                    self.st["clip_divides"] += 1
                    t = frac15(dp, dq)
                    out.append(tuple(p[c] + (((q[c] - p[c]) * t) >> 15) for c in range(3)))
            pts = out
            if len(pts) < 3:
                return []
        return pts

    def window_clip(self, poly, win):
        """Sutherland-Hodgman in screen space against the convex window."""
        for k in range(len(win)):
            a, b = win[k], win[(k + 1) % len(win)]
            out = []
            ds = [cross2(a, b, p) for p in poly]
            if all(d >= 0 for d in ds):
                continue
            if all(d < 0 for d in ds):
                return []
            self.st["window_clips"] += 1
            for i in range(len(poly)):
                p, q, dp, dq = poly[i], poly[(i + 1) % len(poly)], ds[i], ds[(i + 1) % len(poly)]
                if dp >= 0:
                    out.append(p)
                if (dp >= 0) != (dq >= 0):
                    self.st["clip_divides"] += 1
                    t = frac15(dp, dq)
                    out.append((p[0] + (((q[0] - p[0]) * t) >> 15), p[1] + (((q[1] - p[1]) * t) >> 15)))
            poly = out
            if len(poly) < 3:
                return []
        return poly

    def screen_poly(self, q, win):
        """The quad's screen polygon inside the window, or []."""
        vs = [self.camcoords(i) for i in q["verts"]]
        ocs = [v[3] for v in vs]
        if ocs[0] & ocs[1] & ocs[2] & ocs[3]:
            self.st["frustum_culled"] += 1
            return []
        if any(ocs):
            self.st["frustum_clipped"] += 1
            pts = self.frustum_clip([v[:3] for v in vs])
            scr = [project(*p) for p in pts]
        else:
            scr = [v[4] for v in vs]
        if len(scr) < 3:
            return []
        if win is None:                 # the root: the back end clips to the grid itself,
            if all(p[0] < -64 for p in scr) or all(p[0] > 4672 for p in scr) or \
               all(p[1] < -64 for p in scr) or all(p[1] > 3136 for p in scr):
                return []               # but wholly off screen is dropped
            return scr
        return self.window_clip(scr, win)

    def facing(self, q):
        a, pc = q["axis"], q["plane"]
        return (self.cam.P[a] - pc * 256) * q["normal"] > 0

    def shade_id(self, q):
        a = q["axis"]; u, v = (a + 1) % 3, (a + 2) % 3
        r = q["rect"]
        pl = q["plane"] * 256 - self.cam.P[a]
        cu = (r[0] + r[1]) * 128 - self.cam.P[u]
        cv = (r[2] + r[3]) * 128 - self.cam.P[v]
        d2 = pl * pl + cu * cu + cv * cv
        f = q["face"]
        shade = sum(1 for k in range(1, 8) if d2 <= PL.THRS[f][k])
        if d2 < (25 << 16):
            cid = 0x40000000 | q["index"]
        else:
            cid = (1 << 31) | (f << 16) | (q["plane"] << 8) | (shade << 2) | (q["colour"] - 1)
        return shade, cid

    def camera_box(self):
        for bi, b in enumerate(self.L["boxes"]):
            if all(b[k] * 256 <= self.cam.P[k] < b[k + 3] * 256 for k in range(3)):
                return bi
        return None

    def box(self, bi, win, depth):
        self.st["boxes"] += 1
        quads = self.L["box_quads"][bi]
        for q in quads:
            if q["kind"] != "wall":
                continue
            self.st["quads_tested"] += 1
            if not self.facing(q):
                continue
            self.st["quads_facing"] += 1
            poly = self.screen_poly(q, win)
            if poly:
                shade, cid = self.shade_id(q)
                self.polys.append(dict(order=len(self.polys), verts=poly, colour=q["colour"], shade=shade,
                                       id=cid, quad=q["index"]))
                self.st["emitted"] += 1
        if depth >= MAXDEPTH:
            return
        for q in quads:
            if q["kind"] != "portal" or not self.facing(q):
                continue
            self.st["portals"] += 1
            child = self.screen_poly(q, win)
            if child:
                self.box(q["to"], child, depth + 1)

    def run(self):
        b = self.camera_box()
        if b is not None:
            self.box(b, None, 0)
        return self


def floordiv(a, b):
    return a // b                   # Python floors; the 68000 code adjusts DIVS


class BackEnd:
    """Polygons -> corner owners and side crossings."""

    def __init__(self, polys):
        self.polys = polys
        self.owner = [None] * (37 * 25)
        self.eh = [0] * (37 * 25)
        self.ev = [0] * (37 * 25)
        self.rec_h = [None] * (37 * 25)
        self.rec_v = [None] * (37 * 25)
        self.st = dict(rows=0, cols=0, filled=0, crossings=0, recorded=0, fallback=0, holes=0, edges=0)

    def run(self):
        for o, P in enumerate(self.polys):
            v = P["verts"]
            n = len(v)
            xl, xr, cand = {}, {}, []
            for k in range(n):
                (x1, y1), (x2, y2) = v[k], v[(k + 1) % n]
                self.st["edges"] += 1
                # rows: x at each corner row, for spans and horizontal sides
                if y1 != y2:
                    right = y2 > y1                     # clockwise, y down: going down = right side
                    (xt, yt), (xb, yb) = ((x1, y1), (x2, y2)) if y1 < y2 else ((x2, y2), (x1, y1))
                    dx, dy = xb - xt, yb - yt
                    j = max(0, (yt + 127) >> 7)
                    while j * 128 < yb and j <= 24:
                        if j >= 0:
                            self.st["rows"] += 1
                            x = xt + floordiv((j * 128 - yt) * dx, dy)
                            (xr if right else xl)[j] = x
                            if 1 <= x <= 4608:
                                i = (x - 1) >> 7
                                if i <= 35:
                                    cand.append(("h", i, j, min(3, (x - 128 * i) >> 5), i if right else i + 1))
                        j += 1
                # columns: y at each corner column, for vertical sides
                if x1 != x2:
                    top = x2 > x1                       # going right = top side
                    (xa, ya), (xb_, yb_) = ((x1, y1), (x2, y2)) if x1 < x2 else ((x2, y2), (x1, y1))
                    dx, dy = xb_ - xa, yb_ - ya
                    i = max(0, (xa + 127) >> 7)
                    while i * 128 < xb_ and i <= 36:
                        if i >= 0:
                            self.st["cols"] += 1
                            y = ya + floordiv((i * 128 - xa) * dy, dx)
                            if 1 <= y <= 3072:
                                j = (y - 1) >> 7
                                if j <= 23:
                                    cand.append(("v", i, j, min(3, (y - 128 * j) >> 5), j + 1 if top else j))
                        i += 1
            for j in xl:
                if j in xr:
                    i0 = max(0, (xl[j] + 127) >> 7)
                    i1 = min(36, ((xr[j] + 127) >> 7) - 1)
                    for i in range(i0, i1 + 1):
                        k = j * 37 + i
                        if self.owner[k] is None:
                            self.owner[k] = o
                            self.st["filled"] += 1
            for kind, i, j, s, inside in cand:
                self.st["crossings"] += 1
                k = j * 37 + i
                kin = j * 37 + inside if kind == "h" else inside * 37 + i
                rec = self.rec_h if kind == "h" else self.rec_v
                if rec[k] is None and self.owner[kin] == o:
                    rec[k] = s
                    self.st["recorded"] += 1
        for j in range(25):
            for i in range(37):
                k = j * 37 + i
                if self.owner[k] is None:
                    self.st["holes"] += 1
        for j in range(25):
            for i in range(37):
                k = j * 37 + i
                if i < 36 and self.owner[k] != self.owner[k + 1]:
                    s = self.rec_h[k]
                    if s is None:
                        s = 1; self.st["fallback"] += 1
                    self.eh[k] = s * 2 + 1
                if j < 24 and self.owner[k] != self.owner[k + 37]:
                    s = self.rec_v[k]
                    if s is None:
                        s = 1; self.st["fallback"] += 1
                    self.ev[k] = s * 2 + 1
        return self


SPLITS = [(0, 1), (0, 2), (0, 3), (1, 2), (1, 3), (2, 3)]


def split_lut():
    """near-corner mask -> (A, B, near group is A+1..B)"""
    lut = {}
    for m in range(1, 15):
        mm = m
        if m in (5, 10):
            mm = m & -m                 # two opposite corners: keep the first
        for s, e in SPLITS:
            g1 = sum(1 << c for c in range(4) if s < c <= e)
            if g1 == mm:
                lut[m] = (s, e, 1); break
            if g1 == (~mm & 15):
                lut[m] = (s, e, 0); break
    return lut


SPLIT_LUT = split_lut()


def tiles2(be, polys):
    """Per tile: (B palette, B level, A entry or None), like pipeline.tiles."""
    out = {}
    st = dict(tiles=0, solid=0, edge=0, a_tiles=0, fallback=0)
    hole = dict(colour=1, shade=0, id=-1, order=1 << 20)
    rec = lambda k: polys[be.owner[k]] if be.owner[k] is not None else hole
    for j in range(24):
        for i in range(36):
            st["tiles"] += 1
            k = j * 37 + i
            ks = [k, k + 1, k + 38, k + 37]
            c = [rec(x) for x in ks]
            if c[0] is c[1] is c[2] is c[3]:
                st["solid"] += 1
                out[(i, j)] = (c[0]["colour"] - 1, c[0]["shade"], None)
                continue
            st["edge"] += 1
            near = min(x["order"] for x in c)
            m = sum(1 << g for g in range(4) if c[g]["order"] == near)
            A, B, ing1 = SPLIT_LUT[m]
            qv = [be.eh[k], be.ev[k + 1], be.eh[k + 37], be.ev[k]]
            qa, qb = qv[A], qv[B]
            if not qa:
                qa = 3; st["fallback"] += 1
            if not qb:
                qb = 3; st["fallback"] += 1
            g1 = A + 1 if ing1 else 0
            nr, fr = (c[A + 1], c[0]) if ing1 else (c[0], c[A + 1])
            pn, n, pf, f = nr["colour"] - 1, nr["shade"], fr["colour"] - 1, fr["shade"]
            same = pn == pf and n == f
            line = 1 if same else 0
            if same and n == 0:
                out[(i, j)] = (pf, f, None)
                continue
            st["a_tiles"] += 1
            out[(i, j)] = (pf, f, (pn, n - line, PL.shape_key(A, qa, B, qb, g1, line)))
    return out, st
