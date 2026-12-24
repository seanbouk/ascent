"""Integer model of the fixed-point renderer, stage by stage.

Every 68000 kernel in harness/kernels is checked against this model bit for
bit, and the model is checked against the JS prototype. Stages:
  vis     face fills (divide-free per corner) and rays (divide-free DDA),
          driven by the prototype's own list of face draws and rays
  lines   edges by following each surface-boundary segment across the grid
  tiles   tile emission (plane A edge tile, plane B solid tile per tile)
  render  palette-index picture from the tile output, like the prototype's fb

Fixed point: camera 8.8; ray at corner (i,j) D = D00 + i*RX + j*UY, s1.14
words (exactly affine, so every edge function is affine over the corner grid);
F = D_q*pl - D_a*g is an exact s9.22 long.
"""
import math, struct
from fractions import Fraction

N, CW, CH, FOC = 24, 37, 25, 152
BIAS = [1, 1, 2, 0, .4, .4]
FULL = (0, 36, 0, 24)          # corner bounds i0,i1,j0,j1 (tiles i0..i1-1)
VIEWS = {"32x20": FULL, "28x16": (2, 34, 2, 22), "32x16": (0, 36, 2, 22)}
ZNEAR = 209715                 # 0.05 in s9.22

LV = [0, 52, 87, 116, 144, 172, 206, 255]
PAL = [['001', '111', '211', '321', '431', '532', '642', '763'],
       ['001', '011', '012', '023', '133', '144', '255', '476'],
       ['001', '101', '201', '312', '412', '522', '633', '754'],
       ['000', '112', '334', '667', '711', '750', '777', '223']]
RGB = [tuple(LV[int(ch)] for ch in c) for p in PAL for c in p]
LUM100 = [[round((LV[int(c[0])] * .3 + LV[int(c[1])] * .59 + LV[int(c[2])] * .11) * 100) for c in p] for p in PAL]


def thresholds():
    out = []
    for f in range(6):
        row = [0x7FFFFFFF]
        for k in range(1, 8):
            x = (8 - k - BIAS[f]) / 0.42
            row.append(-1 if x < 0 else int(x * x * 65536))
        row.append(-1)
        out.append(row)
    return out


THRS = thresholds()


def q14(x):
    return max(-32768, min(32767, round(x * 16384)))


def tdiv(a, b):
    """68000 DIVS: truncating quotient, None on overflow."""
    q = abs(a) // abs(b)
    if (a < 0) != (b < 0):
        q = -q
    return q if -32768 <= q <= 32767 else None


class Cam:
    def __init__(self, fr):
        self.P = [round(v * 256) for v in fr["p"]]
        f, r, u = fr["f"], fr["r"], fr["u"]
        # anchored at the screen centre (corner 18,12) so rounding in RX/UY
        # builds up over at most 18 and 12 steps instead of 36 and 24
        self.RX = [q14(r[c] * 8 / FOC) for c in range(3)]
        self.UY = [q14(-u[c] * 8 / FOC) for c in range(3)]
        self.D00 = [q14(f[c]) - 18 * self.RX[c] - 12 * self.UY[c] for c in range(3)]
        self.R, self.U, self.Fv = [q14(v) for v in r], [q14(v) for v in u], [q14(v) for v in f]

    def D(self, i, j):
        return [self.D00[c] + i * self.RX[c] + j * self.UY[c] for c in range(3)]


class World:
    def __init__(self, m):
        self.m = m

    def get(self, x, y, z):
        if 0 <= x < N and 0 <= y < N and 0 <= z < N:
            return self.m[x + N * (y + N * z)]
        return 0xFF


def surf_rec(cam, world, x, y, z, f):
    a = f >> 1; b = (a + 1) % 3; c = (a + 2) % 3
    q = [x, y, z]
    pc = q[a] + (f & 1)
    pl = pc * 256 - cam.P[a]
    gb = q[b] * 256 - cam.P[b]
    gc = q[c] * 256 - cam.P[c]
    d2 = pl * pl + (gb + 128) ** 2 + (gc + 128) ** 2
    shade = sum(1 for k in range(1, 8) if d2 <= THRS[f][k])
    near = 1 if d2 < (25 << 16) else 0
    col = world.get(x, y, z)
    if near:
        cid = ((x + 32 * y + 1024 * z) << 3) | f
    else:
        cid = (1 << 31) | (f << 16) | (pc << 8) | (shade << 2) | ((col - 1) & 3)
    return dict(id=cid, face=f, pc=pc, x=x, y=y, z=z, col=col, shade=shade, near=near,
                pl=pl, a=a, b=b, c=c, gb=gb, gc=gc)


# ---------------------------------------------------------------- vis
class Vis:
    """Face fills and rays, following the prototype's event list."""

    def __init__(self, cam, world, region=FULL):
        self.cam, self.world, self.region = cam, world, region
        self.corner = [None] * (CW * CH)
        self.vcache = {}
        self.drawn = []
        self.st = dict(faces=0, culled=0, bbox=0, inside=0, written=0, rays=0, raysteps=0, verts=0)

    def inregion(self, i, j):
        i0, i1, j0, j1 = self.region
        return i0 <= i <= i1 and j0 <= j <= j1

    def vertex(self, X, Y, Z):
        key = (X, Y, Z)
        v = self.vcache.get(key)
        if v:
            return v
        self.st["verts"] += 1
        cam = self.cam
        w = [X * 256 - cam.P[0], Y * 256 - cam.P[1], Z * 256 - cam.P[2]]
        xc = sum(w[k] * cam.R[k] for k in range(3))
        yc = sum(w[k] * cam.U[k] for k in range(3))
        zc = sum(w[k] * cam.Fv[k] for k in range(3))
        if zc < ZNEAR:
            v = (False, 0, 0, xc, yc, zc)
        else:
            # corner coordinates in 1/16 corner, from one divide each
            zz = zc >> 13
            ix = tdiv((xc >> 13) * 304, zz)
            jy = tdiv(-((yc >> 13) * 304), zz)
            ix = 3200 if ix is None and xc > 0 else -3200 if ix is None else ix
            jy = 3200 if jy is None and yc < 0 else -3200 if jy is None else jy
            v = (True, ix + 18 * 16, jy + 12 * 16, xc, yc, zc)
        self.vcache[key] = v
        return v

    def clip(self, va, vb):
        """Where the edge from a front vertex to a vertex behind meets the near
        plane, projected (1/16 corner). One divide for the edge fraction."""
        x1, y1, z1 = va[3:]; x2, y2, z2 = vb[3:]
        t = (((z1 - ZNEAR) >> 13) << 14) // max(1, (z1 - z2) >> 13)      # s.14, 0..1
        t = min(t, 16384)
        x = x1 + (((x2 - x1) >> 14) * t)
        y = y1 + (((y2 - y1) >> 14) * t)
        zz = ZNEAR >> 13
        ix = tdiv((x >> 13) * 304, zz); jy = tdiv(-((y >> 13) * 304), zz)
        ix = 3200 if ix is None and x > 0 else -3200 if ix is None else ix
        jy = 3200 if jy is None and y < 0 else -3200 if jy is None else jy
        return (True, ix + 18 * 16, jy + 12 * 16)

    def bbox(self, verts, outer=False):
        i0, i1, j0, j1 = self.region
        if not all(v[0] for v in verts):
            if len(verts) == 4:          # a face: clip its outline at the near plane
                pts = [v for v in verts if v[0]]
                self.st["clipped"] = self.st.get("clipped", 0) + 1
                for a_, b_ in ((0, 1), (1, 3), (3, 2), (2, 0)):
                    va, vb = verts[a_], verts[b_]
                    if va[0] != vb[0]:
                        pts.append(self.clip(va, vb) if va[0] else self.clip(vb, va))
                verts = pts
            elif verts[0][0] or verts[1][0]:   # a segment with one end behind
                verts = [verts[0], self.clip(verts[0], verts[1])] if verts[0][0] else \
                        [verts[1], self.clip(verts[1], verts[0])]
            else:
                return None                       # wholly behind: no corner ray reaches it
        # 1/16-corner values, widened by 1/16 for rounding. Faces want the
        # corners inside (ceil(min)..floor(max)); segments want every side
        # they can cross (floor(min)..ceil(max)).
        mi, ma = min(v[1] for v in verts) - 1, max(v[1] for v in verts) + 1
        mj, mb = min(v[2] for v in verts) - 1, max(v[2] for v in verts) + 1
        if outer:
            lo_i, hi_i, lo_j, hi_j = mi >> 4, (ma + 15) >> 4, mj >> 4, (mb + 15) >> 4
        else:
            lo_i, hi_i, lo_j, hi_j = (mi + 15) >> 4, ma >> 4, (mj + 15) >> 4, mb >> 4
        return max(i0, lo_i), min(i1, hi_i), max(j0, lo_j), min(j1, hi_j)

    def face_verts(self, rec):
        a, b, c = rec["a"], rec["b"], rec["c"]
        q = [rec["x"], rec["y"], rec["z"]]
        out = []
        for v in range(4):
            w = [0, 0, 0]
            w[a] = rec["pc"]; w[b] = q[b] + (v & 1); w[c] = q[c] + (v >> 1)
            out.append(self.vertex(*w))
        return out

    def draw_face(self, x, y, z, f):
        cam = self.cam
        a = f >> 1
        cc = [x, y, z][a]
        facing = cam.P[a] > (cc + 1) * 256 if f & 1 else cam.P[a] < cc * 256
        if not facing:
            self.st["culled"] += 1
            return
        rec = surf_rec(cam, self.world, x, y, z, f)
        verts = self.face_verts(rec)
        if not any(v[0] for v in verts):
            self.st["culled"] += 1
            return
        I0, I1, J0, J1 = self.bbox(verts)
        if I0 > I1 or J0 > J1:
            self.st["culled"] += 1
            return
        self.st["faces"] += 1
        self.drawn.append(rec)
        b, c, pl, gb, gc = rec["b"], rec["c"], rec["pl"], rec["gb"], rec["gc"]
        sg = 1 if pl > 0 else -1
        def inside(i, j):
            self.st["bbox"] += 1
            Dv = cam.D(i, j)
            Da = Dv[a]
            if sg * Da <= 0:
                return None
            Fb0 = Dv[b] * pl - Da * gb
            Fc0 = Dv[c] * pl - Da * gc
            if sg * Fb0 < 0 or sg * (Fb0 - Da * 256) > 0 or sg * Fc0 < 0 or sg * (Fc0 - Da * 256) > 0:
                return None
            return Da
        # a projected face is convex: each row's inside corners are one run.
        # Start each row where the last one started, walk left or right to
        # the run's start, then along it; stop after the last non-empty row.
        start, seen = I0, False
        for j in range(J0, J1 + 1):
            i = start
            if inside(i, j) is not None:
                while i > I0 and inside(i - 1, j) is not None:
                    i -= 1
            else:
                while i < I1:
                    i += 1
                    if inside(i, j) is not None:
                        break
                else:
                    if seen:
                        break
                    continue
            seen, start = True, i
            run = []
            while i <= I1:
                Da = inside(i, j)
                if Da is None:
                    break
                run.append((i, Da))
                i += 1
            self.st["bbox"] -= len(run) and 1   # the run's first corner was tested above already
            for i, Da in run:
                self.st["inside"] += 1
                n = j * CW + i
                o = self.corner[n]
                if o:
                    keep = (o["pl"] * Da <= pl * o["Da"]) if o["Da"] * Da > 0 else (o["pl"] * Da >= pl * o["Da"])
                    if keep:
                        continue
                self.st["written"] += 1
                self.corner[n] = dict(rec, Da=Da, key=(x, y, z, f))

    def cast(self, i, j):
        cam, world = self.cam, self.world
        self.st["rays"] += 1
        Dv = cam.D(i, j)
        sg = [1 if d >= 0 else -1 for d in Dv]
        ad = [max(1, abs(d)) for d in Dv]
        cell = [p >> 8 for p in cam.P]
        n = [((cell[k] + 1) * 256 - cam.P[k]) if sg[k] > 0 else (cam.P[k] - cell[k] * 256) for k in range(3)]
        W = [(ad[1] * ad[2]) >> 14, (ad[0] * ad[2]) >> 14, (ad[0] * ad[1]) >> 14]
        T = [n[k] * W[k] for k in range(3)]
        face, col = 0, 0
        for _ in range(80):
            self.st["raysteps"] += 1
            if T[0] < T[1] and T[0] < T[2]:
                k = 0
            elif T[1] < T[2]:
                k = 1
            else:
                k = 2
            T[k] += W[k] << 8
            cell[k] += sg[k]
            face = 2 * k + (sg[k] < 0)
            col = world.get(*cell)
            if col == 0xFF:
                col = 1
                break
            if col:
                break
        x, y, z = cell
        rec = surf_rec(cam, world, x, y, z, face)
        rec["col"] = col
        return dict(rec, Da=Dv[rec["a"]], key=(x, y, z, face))

    def probe(self, i, j):
        if not self.inregion(i, j):
            return
        r = self.cast(i, j)
        n = j * CW + i
        o = self.corner[n]
        if o and o["key"] == r["key"]:
            return
        self.corner[n] = r

    def run(self, events):
        for e in events:
            if e[0] == 0:
                self.draw_face(*e[1:5])
            else:
                self.probe(e[1], e[2])
        # corners no face covered and the prototype didn't probe (its faces
        # covered them): cast rays, as the hole pass would
        i0, i1, j0, j1 = self.region
        self.st["extra_rays"] = 0
        for j in range(j0, j1 + 1):
            for i in range(i0, i1 + 1):
                if self.corner[j * CW + i] is None:
                    self.st["extra_rays"] += 1
                    self.corner[j * CW + i] = self.cast(i, j)
        return self


def js_corners(fr, cam, world):
    """The prototype's own corner grid, as records (for stages fed by JS corners)."""
    out = []
    for n in range(CW * CH):
        blk = fr["cK"][n] // 6
        x, y, z = blk % N, (blk // N) % N, blk // (N * N)
        f = fr["cF"][n]
        rec = surf_rec(cam, world, x, y, z, f)
        Dv = cam.D(n % CW, n // CW)
        out.append(dict(rec, Da=Dv[rec["a"]], key=(x, y, z, f)))
    return out


# ---------------------------------------------------------------- lines
def slot(F, d, K, exact):
    if d == 0:
        return None
    if exact:
        s = Fraction(F, d)
        return s if 0 <= s < 1 else None
    if d < 0:
        F, d = -F, -d
    if F < 0 or F >= d:
        return None
    return (F << K) // d


class Lines:
    """Edges by following each surface-boundary segment of the drawn faces."""

    def __init__(self, cam, world, corners, drawn, vis, K=6, exact=False, region=FULL):
        self.cam, self.world, self.c, self.drawn, self.vis = cam, world, corners, drawn, vis
        self.K, self.exact, self.region = K, exact, region
        self.NONE = 1 if exact else (1 << K)
        self.st = dict(segments=0, neighbour_tests=0, sides_in_bbox=0, sweep_cols=0, sweep_rows=0, id_hits=0, crossings=0, edges=0,
                       depth=0, end_checks=0)

    def neighbour_id(self, rec, q, step):
        cell = [rec["x"], rec["y"], rec["z"]]
        cell[q] += step
        m = self.world.get(*cell)
        if m == 0 or m == 0xFF:
            return None
        cov = list(cell); cov[rec["a"]] += 1 if rec["face"] & 1 else -1
        if self.world.get(*cov) != 0:
            return None
        return surf_rec(self.cam, self.world, *cell, rec["face"])["id"]

    def segments(self):
        segs = []
        for rec in self.drawn:
            for q, r in ((rec["b"], rec["c"]), (rec["c"], rec["b"])):
                for which in (0, 1):
                    self.st["neighbour_tests"] += 1
                    nid = self.neighbour_id(rec, q, 1 if which else -1)
                    if nid == rec["id"]:
                        continue
                    qc = [rec["x"], rec["y"], rec["z"]]
                    segs.append(dict(rec=rec, q=q, r=r, L=qc[q] + which, r0=qc[r]))
        return segs

    def F(self, i, j, rec, axis, line):
        Dv = self.cam.D(i, j)
        return Dv[axis] * rec["pl"] - Dv[rec["a"]] * (line * 256 - self.cam.P[axis])

    def run(self):
        cam, K, ex = self.cam, self.K, self.exact
        i0, i1, j0, j1 = self.region
        s1 = {}; s2 = {}
        segs = self.segments()
        self.st["segments"] = len(segs)
        for sgm in segs:
            rec, q, r, L, r0 = sgm["rec"], sgm["q"], sgm["r"], sgm["L"], sgm["r0"]
            A = rec["id"]
            sg = 1 if rec["pl"] > 0 else -1
            ends = []
            for rr in (r0, r0 + 1):
                w = [0, 0, 0]; w[rec["a"]] = rec["pc"]; w[q] = L; w[r] = rr
                ends.append(self.vis.vertex(*w))
            bb = self.vis.bbox(ends, outer=True)
            if bb is None:
                continue
            I0, I1, J0, J1 = bb
            # sweep: each column of corners crosses the line on at most one
            # vertical side, each row on at most one horizontal side
            sides = []
            Fl = lambda i, j: self.F(i, j, rec, q, L)
            for i in range(I0, I1 + 1):
                self.st["sweep_cols"] += 1
                for j in range(J0, J1):
                    if slot(Fl(i, j), Fl(i, j) - Fl(i, j + 1), K, False) is not None:
                        sides.append(("v", i, j)); break
            for j in range(J0, J1 + 1):
                self.st["sweep_rows"] += 1
                for i in range(I0, I1):
                    if slot(Fl(i, j), Fl(i, j) - Fl(i + 1, j), K, False) is not None:
                        sides.append(("h", i, j)); break
            for kind, i, j in sides:
                self.st["sides_in_bbox"] += 1
                n1 = j * CW + i
                n2 = n1 + (1 if kind == "h" else CW)
                ida, idb = self.c[n1]["id"], self.c[n2]["id"]
                if ida == idb or (ida != A and idb != A):
                    continue
                self.st["id_hits"] += 1
                i2, j2 = (i + 1, j) if kind == "h" else (i, j + 1)
                F1 = self.F(i, j, rec, q, L); F2 = self.F(i2, j2, rec, q, L)
                s = slot(F1, F1 - F2, K, ex)
                if s is None:
                    continue
                self.st["crossings"] += 1
                ok = True
                for e in (0, 1):
                    E1 = sg * self.F(i, j, rec, r, r0 + e); E2 = sg * self.F(i2, j2, rec, r, r0 + e)
                    if e:
                        E1, E2 = -E1, -E2           # condition is always "value >= 0"
                    if E1 >= 0 and E2 >= 0:
                        continue
                    if E1 < 0 and E2 < 0:
                        ok = False; break
                    self.st["end_checks"] += 1
                    if ex:
                        if E1 + s * (E2 - E1) < 0:
                            ok = False; break
                        continue
                    se = slot(E1, E1 - E2, K, False)
                    if E1 >= 0:
                        if se is not None and s > se:
                            ok = False; break
                    else:
                        if se is None or s < se:
                            ok = False; break
                if not ok:
                    continue
                key = (kind, n1)
                if ida == A:
                    s1[key] = min(s1.get(key, self.NONE), s)
                if idb == A:
                    s2[key] = max(s2.get(key, -1), s)
        eh = [0] * (CW * CH); ev = [0] * (CW * CH)
        for kind in ("h", "v"):
            for j in range(j0, j1 + (1 if kind == "h" else 0)):
                for i in range(i0, i1 + (0 if kind == "h" else 1)):
                    n1 = j * CW + i
                    n2 = n1 + (1 if kind == "h" else CW)
                    if self.c[n1]["id"] == self.c[n2]["id"]:
                        continue
                    self.st["edges"] += 1
                    key = (kind, n1)
                    a = s1.get(key, self.NONE)
                    b = s2.get(key, -1)
                    b = 0 if b == -1 else b
                    out = eh if kind == "h" else ev
                    out[n1] = self.combine(n1, n2, kind, a, b) * 2 + 1
        return eh, ev

    def combine(self, n1, n2, kind, s1, s2):
        K, ex = self.K, self.exact
        c1, c2 = self.c[n1], self.c[n2]
        if c1["face"] == c2["face"] and c1["pc"] == c2["pc"]:
            s = s1
        elif s1 <= s2:
            return min(3, int((s1 + s2) * 2) if ex else (s1 + s2) >> (K - 1))
        else:
            self.st["depth"] += 1
            S = self.cam.RX if kind == "h" else self.cam.UY
            D1 = self.cam.D(n1 % CW, n1 // CW)
            if ex:
                m = Fraction(s1 + s2) / 2
                near1 = (D1[c1["a"]] + S[c1["a"]] * m) / c1["pl"] >= (D1[c2["a"]] + S[c2["a"]] * m) / c2["pl"]
            else:
                m2 = s1 + s2
                da1 = D1[c1["a"]] + ((S[c1["a"]] * m2) >> (K + 1))
                da2 = D1[c2["a"]] + ((S[c2["a"]] * m2) >> (K + 1))
                X1, X2 = da1 * c2["pl"], da2 * c1["pl"]
                near1 = X1 >= X2 if (c1["pl"] ^ c2["pl"]) >= 0 else X1 <= X2
            s = s1 if near1 else s2
        return min(3, int(s * 4) if ex else s >> (K - 2))


# ---------------------------------------------------------------- tiles
def PT(s, q):
    return [(q, 0), (8, q), (q, 8), (0, q)][s]


CORN = [(0, 0), (8, 0), (8, 8), (0, 8)]
_masks = {}


def shape_mask(s1, q1, s2, q2, corner, line):
    k = (s1, q1, s2, q2, corner, line)
    m = _masks.get(k)
    if m:
        return m
    x1, y1 = PT(s1, q1); x2, y2 = PT(s2, q2)
    L = math.hypot(x2 - x1, y2 - y1)
    g = lambda x, y: ((x - x1) * (y2 - y1) - (y - y1) * (x2 - x1)) / L
    v = g(*CORN[corner]); sgn = (v > 0) - (v < 0)
    m = []
    for y in range(8):
        for x in range(8):
            d = g(x + .5, y + .5)
            if line:
                m.append(1 if (abs(d) <= .55 and x + 1 >= min(x1, x2) - .5 and x <= max(x1, x2) + .5
                               and y + 1 >= min(y1, y2) - .5 and y <= max(y1, y2) + .5) else 0)
            else:
                m.append(1 if d * sgn > 0 else 0)
    _masks[k] = m
    return m


def shape_key(s1, q1, s2, q2, corner, line):
    return (s1 << 9) | ((q1 >> 1) << 7) | (s2 << 5) | ((q2 >> 1) << 3) | (corner << 1) | line


def key_parts(k):
    return ((k >> 9) & 3, ((k >> 7) & 3) * 2 + 1, (k >> 5) & 3, ((k >> 3) & 3) * 2 + 1, (k >> 1) & 3, k & 1)


def nearer_first(ca, cb):
    """True if corner record ca is farther than cb (t_a > t_b), by cross-multiply."""
    return (ca["pl"] * cb["Da"] > cb["pl"] * ca["Da"]) if ca["Da"] * cb["Da"] > 0 else \
           (ca["pl"] * cb["Da"] < cb["pl"] * ca["Da"])


def tiles(corners, eh, ev, region=FULL):
    """Per tile: (B palette, B level, A entry or None) where A = (palette, colour, key)."""
    i0, i1, j0, j1 = region
    out = {}
    st = dict(tiles=0, solid=0, edge=0, multi=0, a_tiles=0)

    def diff(a, b):
        return abs(LUM100[a["col"] - 1][a["shade"]] - LUM100[b["col"] - 1][b["shade"]]) * 10 + \
            (88000 if a["col"] != b["col"] else 0) + (6600 if a["id"] != b["id"] else 0)
    for j in range(j0, j1):
        for i in range(i0, i1):
            st["tiles"] += 1
            k = j * CW + i
            c = [corners[k], corners[k + 1], corners[k + CW + 1], corners[k + CW]]
            qv = [eh[k], ev[k + 1], eh[k + CW], ev[k]]
            sd = [s for s in range(4) if qv[s]]
            if len(sd) < 2:
                st["solid"] += 1
                out[(i, j)] = (c[0]["col"] - 1, c[0]["shade"], None)
                continue
            st["edge"] += 1
            best, A, B = None, 0, 0
            if len(sd) > 2:
                st["multi"] += 1
            for x in range(len(sd)):
                for y in range(x + 1, len(sd)):
                    s, e = sd[x], sd[y]
                    v = 0
                    for g in range(4):
                        for h in range(g + 1, 4):
                            if (s < g <= e) == (s < h <= e):
                                v += diff(c[g], c[h])
                    if best is None or v < best:
                        best, A, B = v, s, e
            g1 = [g for g in range(4) if A < g <= B]
            g2 = [g for g in range(4) if not (A < g <= B)]
            if nearer_first(c[g1[0]], c[g2[0]]):
                g1, g2 = g2, g1
            near, far = c[g1[0]], c[g2[0]]
            pn, pf, n, f = near["col"] - 1, far["col"] - 1, near["shade"], far["shade"]
            same = pn == pf and n == f
            line = 1 if same else 0
            if same and n == 0:
                out[(i, j)] = (pf, f, None)
                continue
            st["a_tiles"] += 1
            out[(i, j)] = (pf, f, (pn, n - line, shape_key(A, qv[A], B, qv[B], g1[0], line)))
    return out, st


def render(tl, region=FULL):
    """Palette-index picture (288x192 like the prototype's fb; 0 outside the region)."""
    fb = [0] * (288 * 192)
    for (i, j), (pb, lb, a) in tl.items():
        for y in range(8):
            row = (j * 8 + y) * 288 + i * 8
            for x in range(8):
                fb[row + x] = pb * 8 + lb
        if a:
            pa, ca, key = a
            m = shape_mask(*key_parts(key))
            for y in range(8):
                for x in range(8):
                    if m[y * 8 + x]:
                        fb[(j * 8 + y) * 288 + i * 8 + x] = pa * 8 + ca
    return fb


def write_png(path, w, h, rgb_rows):
    import zlib
    raw = b"".join(b"\x00" + bytes(r) for r in rgb_rows)
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + \
        chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    open(path, "wb").write(png)


def fb_rows(fb, x0=16, y0=16, w=256, h=160, scale=2):
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row.extend(RGB[fb[(y0 + y) * 288 + x0 + x] & 31] * scale)
        for _ in range(scale):
            rows.append(row)
    return rows


# ---------------------------------------------------------------- nametables
def _flip(m, h, v):
    return tuple(m[(7 - y if v else y) * 8 + (7 - x if h else x)] for y in range(8) for x in range(8))


def build_lut():
    """Shape table: key -> (flips << 11) | canonical_id * 8, plus canonical masks."""
    canon, ids, lut = [], {}, [0] * 2048
    for key in range(2048):
        s1, q1, s2, q2, corner, line = key_parts(key)
        if s1 >= s2:
            continue
        m = tuple(shape_mask(s1, q1, s2, q2, corner, line))
        c = min(_flip(m, h, v) for h in (0, 1) for v in (0, 1))
        if c not in ids:
            ids[c] = len(canon); canon.append(c)
        h, v = next((h, v) for h in (0, 1) for v in (0, 1) if _flip(c, h, v) == m)
        lut[key] = (v << 12) | (h << 11) | (ids[c] * 8)
    assert len(canon) <= 255, len(canon)
    return lut, canon


SOLID = 2040


def nt_words(tl, lut):
    out = {}
    for (i, j), (pb, lb, a) in tl.items():
        B = (pb << 13) | (SOLID + lb)
        A = 0
        if a:
            pa, ca, key = a
            A = 0x8000 | (pa << 13) | (lut[key] + ca)
        out[(i, j)] = (A, B)
    return out


def render_nt(nt, canon):
    fb = [0] * (288 * 192)
    for (i, j), (A, B) in nt.items():
        pb, lb = (B >> 13) & 3, (B & 0x7FF) - SOLID
        for y in range(8):
            for x in range(8):
                fb[(j * 8 + y) * 288 + i * 8 + x] = pb * 8 + lb
        if A & 0x8000:
            pa, h, v, idx = (A >> 13) & 3, (A >> 11) & 1, (A >> 12) & 1, A & 0x7FF
            m = _flip(canon[idx >> 3], h, v)
            for y in range(8):
                for x in range(8):
                    if m[y * 8 + x]:
                        fb[(j * 8 + y) * 288 + i * 8 + x] = pa * 8 + (idx & 7)
    return fb
