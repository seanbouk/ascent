"""Run the whole-frame edge pass (kernels/frame.s) and check it.

Reads harness/build/frames.json (from export_frames.py). For each frame it
builds the 68000 inputs (camera snapped to 8.8, rays from per-frame tables),
runs edges_frame once on the Moira core with profiling, and compares every
tile side's crossing pixel (eh/ev) with three references:
  model  the same integer algorithm in Python (should match exactly; a debug aid)
  exact  the same algorithm in exact fractions on the same fixed-point inputs
  js     the prototype's own eh/ev
It also counts the work done (walks, corner and face setups, steps).
Run inside WSL after build.sh:  python3 harness/tools/frame_check.py [K ...]
"""
import json, os, struct, subprocess, sys
from fractions import Fraction
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
BUILD = HERE / "build"
TOOL = os.path.expanduser(os.environ.get("M68KCALL", "~/ascent-harness/bin/m68kcall"))
KS = [k if not k.isdigit() else int(k) for k in sys.argv[1:]] or [4, 6, "6_tuned"]
N, CW, CH, FOC = 24, 37, 25, 152
BIAS = [1, 1, 2, 0, .4, .4]
SUB_HZ = 12.5e6
FP, MAP0, CIN, EH, EV = 0x6000, 0x20000, 0x30000, 0x60000, 0x60400
STRIDE = [1, 32, 1024]

REGIONS = {  # profile symbol -> report group
    "edges_frame": "tables", "scan": "scan", "cross": "combine",
    "ensure": "corner setup", "face_setup": "face setup", "extent": "walk setup",
    "walk_loop": "stepping", "wl_e": "stepping", "step_B": "stepping", "step_E": "stepping",
    "wl_stop_B": "stepping", "wl_stop_E": "stepping", "wl_reach": "stepping",
    "surf_B": "surface tests", "surf_E": "surface tests",
}
GROUPS = ["tables", "scan", "corner setup", "face setup", "walk setup", "stepping",
          "surface tests", "combine"]


def thresholds():
    """THR[face][k], k=0..8: shade >= k iff distance^2 (16.16) <= THR[k]."""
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


class Frame:
    def __init__(self, fr, world, K):
        self.K, self.NONE = K, 1 << K
        self.world = world
        self.P = [round(v * 256) for v in fr["p"]]
        f, r, u = fr["f"], fr["r"], fr["u"]
        d00 = [f[c] - r[c] * 144 / FOC + u[c] * 96 / FOC for c in range(3)]
        rx = [r[c] * 8 / FOC for c in range(3)]
        uy = [-u[c] * 8 / FOC for c in range(3)]
        self.D00L = [round(v * (1 << 30)) + 0x8000 for v in d00]
        self.RXL = [round(v * (1 << 30)) for v in rx]
        self.UYL = [round(v * (1 << 30)) for v in uy]
        self.SW = [[round(v * (1 << 14)) for v in rx], [round(v * (1 << 14)) for v in uy]]
        ids, fslots = {}, {}
        self.corners = []
        for n in range(CW * CH):
            cf, ck = fr["cF"][n], fr["cK"][n]
            blk = ck // 6
            self.corners.append(dict(
                id=ids.setdefault(fr["cI"][n], len(ids) + 1), face=cf, col=fr["cP"][n] + 1,
                cell=[blk % N, (blk // N) % N, blk // (N * N)], shade=fr["cS"][n],
                near=1 if fr["cI"][n] < 1e5 else 0, pc=fr["cC"][n] + (cf & 1),
                fslot=fslots.setdefault(ck, len(fslots)), i=n % CW, j=n // CW))
        self.js_eh, self.js_ev = fr["eh"], fr["ev"]

    # ---------------- inputs for the 68000 ----------------
    def fp_block(self):
        b = bytearray(1024)
        struct.pack_into(">3hH", b, 0, *self.P, 1)
        struct.pack_into(">3l3l3l", b, 8, *self.D00L, *self.RXL, *self.UYL)
        struct.pack_into(">6h", b, 44, *self.SW[0], *self.SW[1])
        for f in range(6):
            struct.pack_into(">9l", b, 512 + f * 36, *THRS[f])
        return bytes(b[:512 + 6 * 36])

    def cin_block(self):
        b = bytearray(16 * CW * CH)
        for n, c in enumerate(self.corners):
            struct.pack_into(">HBBBBBBBBH", b, n * 16, c["id"], c["face"], c["col"], *c["cell"],
                             c["shade"], c["near"], c["pc"], c["fslot"])
        return bytes(b)

    # ---------------- the algorithm in Python ----------------
    def D(self, i, j):
        return [(self.D00L[c] + i * self.RXL[c] + j * self.UYL[c]) >> 16 for c in range(3)]

    def setup(self, n):
        c = self.corners[n]
        f = c["face"]; a = f >> 1; b = (a + 1) % 3; e = (a + 2) % 3
        D = self.D(c["i"], c["j"])
        pl = c["pc"] * 256 - self.P[a]
        Flow, u = {}, {}
        for q in (b, e):
            g = c["cell"][q] * 256 - self.P[q]
            Flow[q] = D[q] * pl - D[a] * g
            u[q] = g + 128
        th = THRS[f]
        return dict(a=a, b=b, e=e, D=D, pl=pl, Flow=Flow, u=u, cell=c["cell"], pc=c["pc"],
                    col=c["col"], near=c["near"], lo=th[c["shade"] + 1], hi=th[c["shade"]],
                    sqa=pl * pl, sq={q: u[q] * u[q] for q in (b, e)}, nbr=(1 if f & 1 else -1))

    def T(self, sd, comp, axis, cc):
        return self.SW[sd][comp] * (cc * 256 - self.P[axis])

    def slot(self, F, d, exact):
        if d == 0:
            return None
        if exact:
            s = Fraction(F, d)
            return s if 0 <= s < 1 else None
        if d < 0:
            F, d = -F, -d
        if F < 0 or F >= d:
            return None
        return (F << self.K) // d

    def extent(self, n, sd, back, exact, st):
        C = self.setup(n)
        st["walks"] += 1
        a, sig = C["a"], (-1 if back else 1)
        SA = sig * self.SW[sd][a] * 256
        Da256 = C["D"][a] * 256
        ax = {}
        for q in (C["b"], C["e"]):
            F = C["Flow"][q]
            d = sig * (self.T(sd, a, q, C["cell"][q]) - self.T(sd, q, a, C["pc"]))
            v = self.slot(F, d, exact)
            if v is not None:
                ax[q] = dict(F=F, d=d, dF=Da256, dd=-SA, dir=-1, w=-C["u"][q], v=v)
                continue
            F -= Da256; d += SA
            v = self.slot(F, d, exact)
            if v is not None:
                ax[q] = dict(F=F, d=d, dF=-Da256, dd=SA, dir=1, w=C["u"][q], v=v)
            else:
                ax[q] = dict(v=None)
        reach = 1 if exact else self.NONE
        key = lambda q: ax[q]["v"] if ax[q]["v"] is not None else reach
        order = [C["b"], C["e"]]
        if C["near"]:
            qq = order[0] if key(order[0]) <= key(order[1]) else order[1]
            A = ax[qq]
            st["line"] = None if A["v"] is None else (a, C["pc"], qq, C["cell"][qq] + (A["dir"] > 0))
            return min(key(q) for q in order)
        cell = list(C["cell"]); sq = dict(C["sq"])
        mp = self.world
        while True:
            q = order[0] if key(order[0]) <= key(order[1]) else order[1]
            if ax[q]["v"] is None:
                st["line"] = None
                return reach
            A = ax[q]
            A["F"] += A["dF"]; A["d"] += A["dd"]; cell[q] += A["dir"]
            st["steps"] += 1
            v = A["v"]
            blk = mp.get(tuple(cell), 0xFF)
            st["line"] = (a, C["pc"], q, cell[q] - A["dir"] + (A["dir"] > 0))
            if blk != C["col"]:
                return v
            nb = list(cell); nb[a] += C["nbr"]
            if mp.get(tuple(nb), 0xFF) != 0:
                return v
            sq[q] += 512 * A["w"] + 65536; A["w"] += 256
            d2 = C["sqa"] + sq[C["b"]] + sq[C["e"]]
            if d2 < (25 << 16) or d2 > C["hi"] or d2 <= C["lo"]:
                return v
            A["v"] = self.slot(A["F"], A["d"], exact)

    def cross(self, n1, n2, sd, exact, st):
        c1, c2 = self.corners[n1], self.corners[n2]
        s1 = self.extent(n1, sd, False, exact, st)
        L1 = st["line"]; st["usedlines"] = [L1]
        st["corners"].add(n1)
        st["faces"].add(c1["fslot"])
        if c1["face"] == c2["face"] and c1["pc"] == c2["pc"]:
            s = s1
            slot = int(s * 4) if exact else s >> (self.K - 2)
        else:
            st["corners"].add(n2); st["faces"].add(c2["fslot"])
            x = self.extent(n2, sd, True, exact, st)
            st["usedlines"] = [L1, st["line"]]
            s2 = 1 - x if exact else self.NONE - x
            if s1 <= s2:
                slot = int((s1 + s2) * 2) if exact else (s1 + s2) >> (self.K - 1)
            else:
                st["depth"] += 1
                C1, C2 = self.setup(n1), self.setup(n2)
                D1, S = C1["D"], self.SW[sd]
                if exact:
                    m = (s1 + s2) / 2
                    inv1 = Fraction(D1[C1["a"]]) + S[C1["a"]] * m
                    inv2 = Fraction(D1[C2["a"]]) + S[C2["a"]] * m
                    near1 = inv1 / C1["pl"] >= inv2 / C2["pl"]
                else:
                    m2 = s1 + s2
                    da1 = D1[C1["a"]] + ((S[C1["a"]] * m2) >> (self.K + 1))
                    da2 = D1[C2["a"]] + ((S[C2["a"]] * m2) >> (self.K + 1))
                    X1, X2 = da1 * C2["pl"], da2 * C1["pl"]
                    near1 = X1 >= X2 if (C1["pl"] ^ C2["pl"]) >= 0 else X1 <= X2
                s = s1 if near1 else s2
                slot = int(s * 4) if exact else s >> (self.K - 2)
        return min(3, slot)

    def run_py(self, exact):
        st = dict(walks=0, steps=0, depth=0, corners=set(), faces=set(), edges=0, lines=set(), line=None)
        eh, ev = [0] * (CW * CH), [0] * (CW * CH)
        for j in range(CH):
            for i in range(CW - 1):
                n = j * CW + i
                if self.corners[n]["id"] != self.corners[n + 1]["id"]:
                    st["edges"] += 1
                    eh[n] = self.cross(n, n + 1, 0, exact, st) * 2 + 1
                    st["lines"].update(x for x in st["usedlines"] if x)
        for j in range(CH - 1):
            for i in range(CW):
                n = j * CW + i
                if self.corners[n]["id"] != self.corners[n + CW]["id"]:
                    st["edges"] += 1
                    ev[n] = self.cross(n, n + CW, 1, exact, st) * 2 + 1
                    st["lines"].update(x for x in st["usedlines"] if x)
        return eh, ev, st


def sides():
    for j in range(CH):
        for i in range(CW - 1):
            yield "h", j * CW + i
    for j in range(CH - 1):
        for i in range(CW):
            yield "v", j * CW + i


def main():
    data = json.loads((BUILD / "frames.json").read_text())
    world = {}
    mapbin = bytearray(b"\xff" * (26 * 1024))
    for z in range(N):
        for y in range(N):
            for x in range(N):
                v = data["map"][x + N * (y + N * z)]
                world[(x, y, z)] = v
                mapbin[(z + 1) * 1024 + y * 32 + x] = v
    (BUILD / "frame_map.bin").write_bytes(mapbin)
    nside = sum(1 for _ in sides())
    for K in KS:
        Kn = int(str(K)[0])
        tot = dict(model=0, exact=0, js=0, exact_js=0, edges=0)
        prof, cycles, stats = {}, [], dict(walks=0, steps=0, depth=0, corners=0, faces=0)
        for fi, fr in enumerate(data["frames"]):
            F = Frame(fr, world, int(str(K)[0]))
            fpb, cinb = BUILD / "frame_fp.bin", BUILD / "frame_cin.bin"
            fpb.write_bytes(F.fp_block()); cinb.write_bytes(F.cin_block())
            p = subprocess.run([TOOL, "--profile", "--mem", f"{BUILD/'frame_map.bin'}@{MAP0:#x}",
                                "--mem", f"{fpb}@{FP:#x}", "--mem", f"{cinb}@{CIN:#x}",
                                "--out", f"{EH:x}:{CW*CH:x}", "--out", f"{EV:x}:{CW*CH:x}",
                                str(BUILD / f"frame_k{K}.bin"), str(BUILD / f"frame_k{K}.sym"),
                                "edges_frame"], input="0\n", capture_output=True, text=True, check=True)
            fl = p.stdout.split()
            cycles.append(int(fl[0]) - 16)
            outs = p.stdout.split("|")[1].split()
            a_eh, a_ev = bytes.fromhex(outs[0]), bytes.fromhex(outs[1])
            for ln in p.stderr.splitlines():
                _, name, c = ln.split()
                g = REGIONS.get(name, name)
                prof[g] = prof.get(g, 0) + int(c)
            m_eh, m_ev, st = F.run_py(False)
            x_eh, x_ev, _ = F.run_py(True)
            for kk in ("walks", "steps", "depth"):
                stats[kk] += st[kk]
            stats["corners"] += len(st["corners"]); stats["faces"] += len(st["faces"])
            stats["lines"] = stats.get("lines", 0) + len(st["lines"])
            for kind, n in sides():
                A = (a_eh if kind == "h" else a_ev)[n]
                M = (m_eh if kind == "h" else m_ev)[n]
                X = (x_eh if kind == "h" else x_ev)[n]
                J = (F.js_eh if kind == "h" else F.js_ev)[n]
                tot["model"] += A != M; tot["exact"] += A != X
                tot["js"] += A != J; tot["exact_js"] += X != J
                tot["edges"] += A != 0
        nf = len(data["frames"])
        avg = sum(cycles) / nf
        print(f"== K={K}: {nf} frames, {tot['edges']/nf:.0f} edges a frame, {nside} sides scanned ==")
        e = tot["edges"]
        print(f"wrong vs model {tot['model']} sides; vs exact {tot['exact']} ({100*tot['exact']/e:.2f}% of edges); "
              f"vs JS {tot['js']} ({100*tot['js']/e:.2f}%); exact vs JS {tot['exact_js']} ({100*tot['exact_js']/e:.2f}%)")
        print(f"per frame: {stats['walks']/nf:.0f} walks, {stats['steps']/nf:.0f} steps, "
              f"{stats['corners']/nf:.0f} corner setups, {stats['faces']/nf:.0f} face setups, "
              f"{stats['depth']/nf:.0f} depth compares, {stats['lines']/nf:.0f} distinct edge lines "
              f"(grid lines in a surface plane) end those walks")
        print(f"cycles a frame: avg {avg:,.0f} ({avg/SUB_HZ*1e3:.1f} ms), worst {max(cycles):,} "
              f"({max(cycles)/SUB_HZ*1e3:.1f} ms), best {min(cycles):,}")
        for g in GROUPS + sorted(set(prof) - set(GROUPS)):
            if g in prof:
                c = prof[g] / nf
                print(f"  {g:<14}{c:>10,.0f} cycles {c/SUB_HZ*1e3:>6.2f} ms {100*prof[g]/sum(prof.values()):>5.1f}%")
        print()


if __name__ == "__main__":
    main()
