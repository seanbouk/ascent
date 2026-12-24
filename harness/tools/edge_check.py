"""Check the 68000 edge-slot kernels against the JS prototype and count cycles.

Reads harness/build/edge_vectors.csv (from export_vectors.py), converts each
test to the fixed-point formats in kernels/edge.s, runs every kernel on the
Moira core through m68kcall, and compares slots with:
  js     the prototype's own float answer (unquantised inputs)
  exact  the exact answer for the quantised inputs (what a perfect 68000
         routine with these formats would give)
Run inside WSL after build.sh:  python3 harness/tools/edge_check.py [m68kcall flags]
"""
import csv, math, os, subprocess, sys
from fractions import Fraction
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
BUILD = HERE / "build"
TOOL = os.path.expanduser(os.environ.get("M68KCALL", "~/ascent-harness/bin/m68kcall"))
EXTRA = sys.argv[1:]
SUB_HZ = 12.5e6


def slot_of(s):
    """The prototype's slot code for a float s."""
    if not math.isfinite(s) or s >= 1:
        return 4
    if s < 0:
        return -1
    return min(3, int(s * 4))


def slot_exact(f1, f2):
    d = f1 - f2
    if d == 0:
        return 4
    s = Fraction(f1, d)
    if s < 0:
        return -1
    if s >= 1:
        return 4
    return int(s * 4)


def q(x, frac):
    v = round(x * (1 << frac))
    return max(-32768, min(32767, v))


def h(v):
    return f"{v & 0xffffffff:x}"


def run(entry, lines):
    p = subprocess.run([TOOL, *EXTRA, str(BUILD / "edge.bin"), str(BUILD / "edge.sym"), entry],
                       input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
    out = []
    for ln in p.stdout.splitlines():
        f = ln.split()
        d0 = int(f[2], 16)
        out.append((int(f[0]), d0 - (1 << 32) if d0 & 0x80000000 else d0))
    return out


def main():
    rows = [list(map(float, r)) for r in list(csv.reader(open(BUILD / "edge_vectors.csv")))[1:]]
    js, ex, regs_f, regs_full = [], [], [], []
    for d1q, d1a, d2q, d2a, pl, g in rows:
        js.append(slot_of((d1q * pl - d1a * g) / ((d1q * pl - d1a * g) - (d2q * pl - d2a * g))
                          if (d1q * pl - d1a * g) != (d2q * pl - d2a * g) else math.inf))
        w = [q(d1q, 14), q(d1a, 14), q(d2q, 14), q(d2a, 14), q(pl, 8), q(g, 8)]
        f1 = w[0] * w[4] - w[1] * w[5]
        f2 = w[2] * w[4] - w[3] * w[5]
        ex.append(slot_exact(f1, f2))
        regs_f.append(f"{h(f1)} {h(f2)}")
        regs_full.append(" ".join(h(v) for v in w))

    n = len(rows)
    inr = [i for i in range(n) if 0 <= ex[i] <= 3]
    js_vs_ex = sum(1 for i in range(n) if js[i] != ex[i])
    print(f"{n} crossing tests from the prototype, {len(inr)} with a crossing on the side "
          f"({100*len(inr)/n:.1f}%)")
    print(f"quantising inputs (camera 8.8, rays s1.14) changes {js_vs_ex} slots vs the JS floats "
          f"({100*js_vs_ex/n:.3f}%)\n")
    print(f"{'kernel':<11}{'vs exact':>10}{'vs JS':>10}{'avg cyc':>9}{'avg hit':>9}{'worst':>7}"
          f"{'us/test':>9}")
    results = {}
    for name, lines in [("edge_cmp", regs_f), ("edge_divu", regs_f), ("edge_divs", regs_f),
                        ("edge_full", regs_full)]:
        r = run(name, lines)
        bad_ex = sum(1 for i in range(n) if r[i][1] != ex[i])
        bad_js = sum(1 for i in range(n) if r[i][1] != js[i])
        cyc = [c - 16 for c, _ in r]  # drop the RTS: inline code would not have it
        avg = sum(cyc) / n
        avg_hit = sum(cyc[i] for i in inr) / len(inr)
        results[name] = (bad_ex, bad_js, avg, avg_hit, max(cyc))
        print(f"{name:<11}{100*bad_ex/n:>9.3f}%{100*bad_js/n:>9.3f}%{avg:>9.1f}{avg_hit:>9.1f}"
              f"{max(cyc):>7}{avg/SUB_HZ*1e6:>9.2f}")
    print("\ncycles exclude the final RTS; 'avg hit' averages only tests with a crossing on the side.")
    # where do divide versions go wrong
    r = run("edge_divu", regs_f)
    wrong = [i for i in range(n) if r[i][1] != ex[i]]
    if wrong:
        by = {}
        for i in wrong:
            by[(ex[i], r[i][1])] = by.get((ex[i], r[i][1]), 0) + 1
        print("edge_divu mismatches (exact -> got):", dict(sorted(by.items(), key=lambda x: -x[1])[:6]))


if __name__ == "__main__":
    main()
