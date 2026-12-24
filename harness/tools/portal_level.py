"""Build the portal test level from the prototype's rooms and corridors.

The prototype carves rooms and corridors out of a solid 24^3 grid and then
adds stripes and free-standing decor blocks. This keeps exactly the carved
space (no decor blocks), splits it into non-overlapping axis-aligned boxes,
finds the rectangular portals where boxes touch, and splits every box face
into wall quads (at most MAXQ units on a side, so distance shading still
bands) and portal quads. Wall colours come from the prototype's own colouring
(nearest room; its colour-3 stripes are left out) of the cells behind each quad.

Run: python harness/tools/portal_level.py
Writes harness/data/portal_level.json (level + the camera of every exported
frame, from harness/build/full.json). Format: see harness/README.md.
"""
import json, math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
N = 24
MAXQ = 4
ROOMS = [[5, 5, 5, 3, 2, 3], [18, 5, 5, 3, 2, 2], [18, 6, 17, 2, 3, 3], [17, 17, 18, 3, 3, 2],
         [6, 17, 17, 3, 2, 3], [5, 16, 6, 2, 3, 2]]
DECOR = [[3, 3, 3, 3], [3, 4, 3, 3], [7, 7, 7, 3], [16, 3, 4, 2], [20, 3, 6, 1], [17, 9, 15, 3], [19, 9, 19, 3],
         [19, 3, 15, 3], [15, 19, 17, 1], [15, 20, 17, 1], [19, 15, 19, 2], [4, 15, 15, 3], [4, 16, 15, 3],
         [8, 19, 19, 3], [4, 13, 5, 1]]


def prototype_map():
    """The prototype's map before decor: 0 = carved, else wall colour 1..3."""
    m = [1] * (N * N * N)
    at = lambda x, y, z: x + N * (y + N * z)

    def carve(x0, x1, y0, y1, z0, z1):
        for z in range(max(1, z0), min(N - 2, z1) + 1):
            for y in range(max(1, y0), min(N - 2, y1) + 1):
                for x in range(max(1, x0), min(N - 2, x1) + 1):
                    m[at(x, y, z)] = 0
    for i, r in enumerate(ROOMS):
        n = ROOMS[(i + 1) % len(ROOMS)]
        carve(r[0] - r[3], r[0] + r[3], r[1] - r[4], r[1] + r[4], r[2] - r[5], r[2] + r[5])
        p = [r[0], r[1], r[2]]
        for a in ([2, 1, 0] if i % 2 else [0, 2, 1]):
            if p[a] == n[a]:
                continue
            q = list(p); q[a] = n[a]
            lo = [min(p[k], q[k]) - 1 for k in range(3)]
            hi = [max(p[k], q[k]) + 1 for k in range(3)]
            carve(lo[0], hi[0], lo[1], hi[1], lo[2], hi[2])
            p[a] = n[a]
    for z in range(N):
        for y in range(N):
            for x in range(N):
                if m[at(x, y, z)]:
                    best, b = 1e9, 0
                    for i, r in enumerate(ROOMS):
                        d = (x - r[0]) ** 2 + (y - r[1]) ** 2 + (z - r[2]) ** 2
                        if d < best:
                            best, b = d, i
                    # the prototype also paints colour-3 stripes; they are colouring, not
                    # space, and would split every wall into 1-unit strips, so they are left out
                    m[at(x, y, z)] = b % 2 + 1
    return m


def boxes_from(m):
    """Greedy split of the carved cells into boxes; tries every axis order and
    keeps the one with fewest boxes. Box = [x0, y0, z0, x1, y1, z1), cells."""
    empty = {(x, y, z) for z in range(N) for y in range(N) for x in range(N) if m[x + N * (y + N * z)] == 0}
    best = None
    for order in ([0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]):
        left, boxes = set(empty), []
        for cell in sorted(empty, key=lambda c: (c[2], c[1], c[0])):
            if cell not in left:
                continue
            lo, hi = list(cell), [c + 1 for c in cell]
            for a in order:
                while True:
                    hi2 = list(hi); hi2[a] += 1
                    slab = [(x, y, z) for x in range(lo[0], hi2[0]) for y in range(lo[1], hi2[1])
                            for z in range(lo[2], hi2[2]) if [x, y, z][a] == hi[a]]
                    if hi[a] < N and all(c in left for c in slab):
                        hi = hi2
                    else:
                        break
            for x in range(lo[0], hi[0]):
                for y in range(lo[1], hi[1]):
                    for z in range(lo[2], hi[2]):
                        left.discard((x, y, z))
            boxes.append(lo + hi)
        if best is None or len(boxes) < len(best):
            best = boxes
    return best


def build():
    m = prototype_map()
    boxes = boxes_from(m)
    owner = {}
    for bi, b in enumerate(boxes):
        for x in range(b[0], b[3]):
            for y in range(b[1], b[4]):
                for z in range(b[2], b[5]):
                    owner[(x, y, z)] = bi
    verts, vidx, quads = [], {}, []

    def V(p):
        p = tuple(p)
        if p not in vidx:
            vidx[p] = len(verts); verts.append(list(p))
        return vidx[p]
    for bi, b in enumerate(boxes):
        lo, hi = b[:3], b[3:]
        for a in range(3):
            u, v = (a + 1) % 3, (a + 2) % 3
            for side in (0, 1):
                pc = lo[a] if side == 0 else hi[a]
                normal = 1 if side == 0 else -1          # points into the box
                # label each unit square of the face by what lies beyond it
                lab = {}
                for iu in range(lo[u], hi[u]):
                    for iv in range(lo[v], hi[v]):
                        c = [0, 0, 0]; c[a] = pc - 1 if side == 0 else pc; c[u] = iu; c[v] = iv
                        c = tuple(c)
                        if c in owner:
                            lab[(iu, iv)] = ("portal", owner[c])
                        else:
                            inb = all(0 <= k < N for k in c)
                            lab[(iu, iv)] = ("wall", m[c[0] + N * (c[1] + N * c[2])] if inb else 1)
                # merge into rectangles: portals whole, walls up to MAXQ, same colour
                done = set()
                for iv in range(lo[v], hi[v]):
                    for iu in range(lo[u], hi[u]):
                        if (iu, iv) in done:
                            continue
                        L = lab[(iu, iv)]
                        lim = 99 if L[0] == "portal" else MAXQ
                        u1 = iu + 1
                        while u1 < hi[u] and u1 - iu < lim and (u1, iv) not in done and lab[(u1, iv)] == L:
                            u1 += 1
                        v1 = iv + 1
                        while v1 < hi[v] and v1 - iv < lim and all((x, v1) not in done and lab[(x, v1)] == L
                                                                    for x in range(iu, u1)):
                            v1 += 1
                        for x in range(iu, u1):
                            for y in range(iv, v1):
                                done.add((x, y))
                        corners = []
                        for du, dv in ((0, 0), (1, 0), (1, 1), (0, 1)):
                            p = [0, 0, 0]; p[a] = pc; p[u] = (iu, u1)[du]; p[v] = (iv, v1)[dv]
                            corners.append(p)
                        q = dict(box=bi, kind=L[0], axis=a, plane=pc, normal=normal,
                                 rect=[iu, u1, iv, v1], verts=[V(p) for p in corners])
                        if L[0] == "portal":
                            q["to"] = L[1]
                        else:
                            q["colour"] = L[1]
                        quads.append(q)
    # winding: clockwise on screen (y down, with the prototype's camera
    # convention) as seen from inside the box, which is when the cross product
    # of the first two edges points into the box
    for q in quads:
        P = [verts[i] for i in q["verts"]]
        e1 = [P[1][k] - P[0][k] for k in range(3)]
        e2 = [P[2][k] - P[1][k] for k in range(3)]
        n = [e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2], e1[0] * e2[1] - e1[1] * e2[0]]
        if n[q["axis"]] * q["normal"] < 0:
            q["verts"] = q["verts"][::-1]
    for bi in range(len(boxes)):
        pass
    return m, boxes, verts, quads


def main():
    m, boxes, verts, quads = build()
    full = json.loads((ROOT / "harness" / "build" / "full.json").read_text())
    cams = [dict(p=f["p"], r=f["r"], u=f["u"], f=f["f"]) for f in full["frames"]]
    out = dict(
        format="portal_level v1",
        grid=N,
        boxes=boxes,
        vertices=verts,
        quads=quads,
        cameras=cams,
        notes=("boxes: [x0,y0,z0,x1,y1,z1) in grid units (cells). vertices: integer grid points. "
               "quads: one per wall rectangle or portal on a box face; axis = the face's normal axis, "
               "plane = its coordinate on that axis, normal = +1/-1 pointing into the box, "
               "rect = [u0,u1,v0,v1) on axes (axis+1)%3, (axis+2)%3, verts = 4 vertex indices, "
               "clockwise on screen (y down) when seen from inside the box. Walls have colour 1..3; "
               "portals have 'to' = the box on the other side. cameras: the prototype's autopilot "
               "camera (p position in grid units, r/u/f right/up/forward unit vectors) for each "
               "exported frame, the same frames as harness/build/full.json. Screen: FOC 152, "
               "X = 144 + (w.r)*152/(w.f), Y = 96 - (w.u)*152/(w.f) in the 288x192 render space "
               "(the 256x160 view is at offset 16,16)."))
    d = ROOT / "harness" / "data"
    d.mkdir(parents=True, exist_ok=True)
    (d / "portal_level.json").write_text(json.dumps(out, indent=None))
    nw = sum(1 for q in quads if q["kind"] == "wall"); npo = sum(1 for q in quads if q["kind"] == "portal")
    print(f"{len(boxes)} boxes, {nw} wall quads, {npo} portal quads (each portal seen from both sides), "
          f"{len(verts)} vertices, {len(cams)} cameras")


if __name__ == "__main__":
    main()
