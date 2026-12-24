"""Check the 68000 extent() walk against the JS prototype and count cycles.

Reads harness/build/walks.json (from export_walks.py). For every recorded walk
it builds the 68000 inputs (camera snapped to 8.8, rays s1.14), runs
walk_k2/3/4/6 on the Moira core with that frame's surface table in RAM, and
compares the resulting slot (which quarter of the side the surface ends in,
or 'reaches the far corner') with:
  js     the prototype's own answer
  exact  the same walk done with exact fractions on the quantised inputs
Run inside WSL after build.sh:  python3 harness/tools/walk_check.py [m68kcall flags]
"""
import json, os, struct, subprocess, sys
from fractions import Fraction
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
BUILD = HERE / "build"
TOOL = os.path.expanduser(os.environ.get("M68KCALL", "~/ascent-harness/bin/m68kcall"))
EXTRA = sys.argv[1:]
N = 24
STRIDE = [2, 64, 2048]
TAB = 0x10000
SUB_HZ = 12.5e6
KS = [2, 3, 4, 6, "pre_k4"]


def q(x, frac):
    return max(-32768, min(32767, round(x * (1 << frac))))


def addr(f, c):
    return TAB + f * 0x10000 + c[0] * 2 + c[1] * 64 + c[2] * 2048


def js_slot(r):
    return 4 if r >= 1 else min(3, int(max(0.0, r) * 4))


def exact_walk(w, cell0, f, a, tab):
    """The walk on quantised inputs with exact arithmetic. Returns (slot, dirs)."""
    D1a, D2a, pl = w["D1a"], w["D2a"], w["pl"]
    st = {}
    for name in ("b", "e"):
        D1q, D2q, p, c = w["D1" + name], w["D2" + name], w["p" + name], w["c" + name]
        x = (D2q - D1q) * D1a - D1q * (D2a - D1a)
        if pl < 0:
            x = -x
        d = (x > 0) - (x < 0)
        st[name] = dict(D1q=D1q, D2q=D2q, p=p, c=c, dir=d)
        if d:
            g = ((c + (1 if d > 0 else 0)) << 8) - p
            st[name]["pre"] = (D1q * pl - D1a * g, D2q * pl - D2a * g, -D1a * 256 * d, -D2a * 256 * d)
        else:
            st[name]["pre"] = (0, 0, 0, 0)
    cell = list(cell0)
    ax = {"b": (a + 1) % 3, "e": (a + 2) % 3}
    target = tab[(f, tuple(cell))]
    for _ in range(64):
        best, bn = None, None
        for name in ("b", "e"):
            s = st[name]
            if not s["dir"]:
                continue
            g = ((s["c"] + (1 if s["dir"] > 0 else 0)) << 8) - s["p"]
            F1 = s["D1q"] * pl - D1a * g
            F2 = s["D2q"] * pl - D2a * g
            if F1 == F2:
                continue
            v = Fraction(F1, F1 - F2)
            if 0 <= v < 1 and (best is None or v < best):
                best, bn = v, name
        if best is None:
            return 4, st
        st[bn]["c"] += st[bn]["dir"]
        cell[ax[bn]] += st[bn]["dir"]
        if tab.get((f, tuple(cell)), -1) != target:
            return int(best * 4), st
    return 4, st


def main():
    frames = json.loads((BUILD / "walks.json").read_text())
    tot = {k: dict(bad_js=0, bad_ex=0, cyc=[], frame=[]) for k in KS}
    ex_vs_js = dir_bad = n = 0
    for fi, fr in enumerate(frames):
        # compact surface ids for this frame; 0xFFFF = no surface
        ids, tab, blob = {}, {}, bytearray(b"\xff" * (6 * 0x10000))
        t = fr["table"]
        i = 0
        for f in range(6):
            for z in range(N):
                for y in range(N):
                    for x in range(N):
                        v = t[i]; i += 1
                        if v == -1:
                            continue
                        cid = ids.setdefault(v, len(ids) + 1)
                        tab[(f, (x, y, z))] = cid
                        struct.pack_into(">H", blob, addr(f, (x, y, z)) - TAB, cid)
        tpath = BUILD / f"walk_table_{fi}.bin"
        tpath.write_bytes(blob)
        lines, expect_js, expect_ex = [], [], []
        for c in fr["calls"]:
            f, cC, cI = c[0], c[1], c[2]
            D1, D2, P = c[3:6], c[6:9], c[9:12]
            cell, dirs, r = c[12:15], c[15:18], c[18]
            a = f >> 1; b = (a + 1) % 3; e = (a + 2) % 3
            Pq = [round(v * 256) for v in P]
            w = dict(D1a=q(D1[a], 14), D2a=q(D2[a], 14), pl=(cC + (f & 1)) * 256 - Pq[a],
                     D1b=q(D1[b], 14), D2b=q(D2[b], 14), pb=Pq[b], cb=cell[b],
                     D1e=q(D1[e], 14), D2e=q(D2[e], 14), pe=Pq[e], ce=cell[e])
            if ids.get(cI) != tab.get((f, tuple(cell))):
                continue  # start cell disagrees with the corner's surface (rare edge case)
            blobi = struct.pack(">hhhhhhhHhhhhHHL", w["D1a"], w["D2a"], w["pl"],
                                w["D1b"], w["D2b"], w["pb"], w["cb"], STRIDE[b],
                                w["D1e"], w["D2e"], w["pe"], w["ce"], STRIDE[e],
                                tab[(f, tuple(cell))], addr(f, cell))
            lines.append("@7000=" + blobi.hex())
            expect_js.append(js_slot(r))
            sx, st = exact_walk(w, cell, f, a, tab)
            pb_, pe_ = st["b"]["pre"], st["e"]["pre"]
            pre = struct.pack(">10l", pb_[0], pb_[1], pe_[0], pe_[1], pb_[2], pb_[3], pe_[2], pe_[3],
                              STRIDE[b] * st["b"]["dir"], STRIDE[e] * st["e"]["dir"])
            lines[-1] += " @7040=" + pre.hex()
            expect_ex.append(sx)
            if st["b"]["dir"] != dirs[b] or st["e"]["dir"] != dirs[e]:
                dir_bad += 1
        n += len(lines)
        ex_vs_js += sum(1 for x, y in zip(expect_ex, expect_js) if x != y)
        for k in KS:
            p = subprocess.run([TOOL, *EXTRA, "--mem", f"{tpath}@{TAB:#x}", str(BUILD / "walk.bin"),
                                str(BUILD / "walk.sym"), f"walk_k{k}" if k != "pre_k4" else "walk_pre_k4"],
                               input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
            fc = 0
            for ln, ej, ee in zip(p.stdout.splitlines(), expect_js, expect_ex):
                fl = ln.split()
                cyc = int(fl[0]) - 16
                v = int(fl[2], 16)
                kk = 4 if k == "pre_k4" else k
                s = 4 if v == (1 << kk) else v >> (kk - 2)
                tot[k]["bad_js"] += s != ej
                tot[k]["bad_ex"] += s != ee
                tot[k]["cyc"].append(cyc)
                fc += cyc
            tot[k]["frame"].append(fc)
        tpath.unlink()
    print(f"{len(frames)} frames, {n} walks ({n/len(frames):.0f} a frame)")
    print(f"quantising inputs changes {ex_vs_js} slots vs JS ({100*ex_vs_js/n:.2f}%); "
          f"step direction differs from JS in {dir_bad} walks\n")
    print(f"{'kernel':<10}{'vs exact':>10}{'vs JS':>9}{'avg cyc':>9}{'worst':>7}{'cyc/frame':>11}"
          f"{'ms/frame':>10}")
    for k in KS:
        T = tot[k]
        avgf = sum(T["frame"]) / len(T["frame"])
        print(f"{('walk_k' + str(k)) if k != 'pre_k4' else 'walk_pre_k4':<10}{100*T['bad_ex']/n:>9.3f}%{100*T['bad_js']/n:>8.2f}%"
              f"{sum(T['cyc'])/n:>9.1f}{max(T['cyc']):>7}{avgf:>11.0f}{avgf/SUB_HZ*1e3:>10.2f}")
    print("\ncycles exclude the final RTS. ms/frame is the sub CPU at 12.5MHz, walks only.")


if __name__ == "__main__":
    main()
