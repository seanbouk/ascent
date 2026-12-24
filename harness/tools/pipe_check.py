"""Run the pipeline kernel (kernels/pipe.s) stage by stage and check it.

For each exported frame (harness/build/full.json, from export_full.py) and
each view size, it builds the 68000 inputs, runs vis_frame, lines_frame and
tiles_frame in one Moira process (memory carries over), and checks each
stage's output bit for bit against the Python model (tools/pipeline.py).
It also compares with the prototype, keeps per-stage cycle counts and
profiles, and can write pictures.

Run inside WSL after build.sh:
  python3 harness/tools/pipe_check.py [--views 32x20,28x16,32x16] [--frames N]
         [--png DIR] [--stages vis,lines,tiles]
Prints a summary and writes harness/build/pipe_results.json.
"""
import argparse, json, os, struct, subprocess, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from pipeline import *

HERE = Path(__file__).resolve().parents[1]
BUILD = HERE / "build"
TOOL = os.path.expanduser(os.environ.get("M68KCALL", "~/ascent-harness/bin/m68kcall"))
FP, EVT, CREC, FREC, EH, EV, NTA, NTB, MAP0 = 0x4000, 0x8000, 0x10000, 0x14000, 0x1C000, 0x1C400, 0x1E000, 0x1E800, 0x20000
SUB_HZ, MAIN_HZ = 12.5e6, 7.67e6
PNG_FRAMES = (0, 6, 12, 18)
PICS, RESULTS = {}, {}
WINDOWS = {"32x20": (16, 272, 16, 176), "28x16": (32, 256, 32, 160), "32x16": (16, 272, 32, 160)}


def window_rows(fb, view, scale=2):
    x0, x1, y0, y1 = WINDOWS.get(view, WINDOWS["32x20"])
    rows = []
    for y in range(16, 176):
        row = []
        for x in range(16, 272):
            c = RGB[fb[y * 288 + x] & 31] if (x0 <= x < x1 and y0 <= y < y1) else (0, 0, 0)
            row.extend(c * scale)
        rows.extend([row] * scale)
    return rows


def side_by_side(path, panels, gap=8):
    rows = [list(r) for r in panels[0]]
    for p_ in panels[1:]:
        for k, r in enumerate(p_):
            rows[k].extend([24, 24, 24] * gap + list(r))
    write_png(path, len(rows[0]) // 3, len(rows), rows)
STAGE_OF = {}   # profile symbol -> stage
for s_ in ("vis_frame", "vis_events", "vis_holes", "surfrec", "vertex", "draw_face", "fill", "fill_walk",
           "cast", "ray_step", "ray_hit", "probe", "facetab", "stride3", "cliptab"):
    STAGE_OF[s_] = "vis"


def fp_block(cam, region, nev):
    b = bytearray(512)
    struct.pack_into(">3hH", b, 0, *cam.P, 1)
    struct.pack_into(">18h", b, 8, *cam.D00, *cam.RX, *cam.UY, *cam.R, *cam.U, *cam.Fv)
    struct.pack_into(">4hh", b, 44, *region, nev)
    for f in range(6):
        struct.pack_into(">9l", b, 256 + f * 36, *THRS[f])
    return bytes(b)


def evt_block(events):
    b = bytearray()
    for e in events:
        if e[0] == 0:
            b += struct.pack(">5h", 0, e[1], e[2], e[3], e[4])
        else:
            b += struct.pack(">5h", 1, e[1], e[2], 0, 0)
    return bytes(b)


def crec_bytes(c):
    if c is None:
        return bytes(16)
    return struct.pack(">LBBBBBBBBhh", c["id"] & 0xffffffff, c["face"], c["col"] & 0xff, c["x"] & 0xff,
                       c["y"] & 0xff, c["z"] & 0xff, c["shade"], c["near"], c["pc"] & 0xff, c["Da"], c["pl"])


def check_fresh():
    src, out = HERE / "kernels" / "pipe.s", BUILD / "pipe.bin"
    if not out.exists() or out.stat().st_mtime < src.stat().st_mtime:
        sys.exit("pipe.bin is older than pipe.s: the build failed or wasn't run")


def run_frame(fr, world_bin, region, stages):
    cam = Cam(fr)
    fpb = BUILD / "pipe_fp.bin"; evb = BUILD / "pipe_evt.bin"
    fpb.write_bytes(fp_block(cam, region, len(fr["events"])))
    evb.write_bytes(evt_block(fr["events"]))
    lines = []
    outs = []
    for st in ("vis", "lines", "tiles"):
        if st in stages:
            lines.append(f"!{st}_frame")
    args = [TOOL, "--profile", "--mem", f"{world_bin}@{MAP0:#x}", "--mem", f"{fpb}@{FP:#x}",
            "--mem", f"{BUILD/'pipe_lut.bin'}@{0x1F000:#x}",
            "--mem", f"{evb}@{EVT:#x}", "--out", f"{CREC:x}:{CW*CH*16:x}", "--out", f"{FREC:x}:2000",
            "--out", f"{EH:x}:{CW*CH:x}", "--out", f"{EV:x}:{CW*CH:x}",
            "--out", f"{NTA:x}:{CW*CH*2:x}", "--out", f"{NTB:x}:{CW*CH*2:x}",
            str(BUILD / "pipe.bin"), str(BUILD / "pipe.sym"), "vis_frame"]
    p = subprocess.run(args, input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
    res = []
    for ln in p.stdout.splitlines():
        head, tail = ln.split("|")
        res.append(dict(cycles=int(head.split()[0]) - 16, out=[bytes.fromhex(x) for x in tail.split()]))
    prof = {}
    for ln in p.stderr.splitlines():
        _, name, c = ln.split()
        prof[name] = int(c)
    return cam, res, prof


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--views", default="32x20")
    ap.add_argument("--frames", type=int, default=0)
    ap.add_argument("--stages", default="vis")
    ap.add_argument("--png", default="")
    a = ap.parse_args()
    check_fresh()
    data = json.loads((BUILD / "full.json").read_text())
    world = World(data["map"])
    mapbin = bytearray(b"\xff" * (26 * 1024))
    for z in range(N):
        for y in range(N):
            for x in range(N):
                mapbin[(z + 1) * 1024 + y * 32 + x] = data["map"][x + N * (y + N * z)]
    wb = BUILD / "pipe_map.bin"; wb.write_bytes(mapbin)
    lut, canon = build_lut()
    (BUILD / "pipe_lut.bin").write_bytes(struct.pack(">2048H", *lut))
    frames = data["frames"][:a.frames] if a.frames else data["frames"]
    stages = a.stages.split(",")
    for view in a.views.split(","):
        region = VIEWS[view]
        tot = dict(vis_cyc=0, crec_bad=0, frec_bad=0, key_vs_js=0, lines_cyc=0, edge_bad=0, edge_vs_js=0,
                   edge_vs_exact=0, exact_vs_js=0, edges=0, tiles_cyc=0, nt_bad=0)
        for fi, fr in enumerate(frames):
            cam, res, prof = run_frame(fr, wb, region, stages)
            vis = Vis(cam, world, region).run(fr["events"])
            r = res[0]
            tot["vis_cyc"] += r["cycles"]
            crec = r["out"][0]
            bad = 0
            i0, i1, j0, j1 = region
            for n in range(CW * CH):
                if not (i0 <= n % CW <= i1 and j0 <= n // CW <= j1):
                    continue
                if crec[n * 16:n * 16 + 16] != crec_bytes(vis.corner[n]):
                    bad += 1
                    if bad <= 3:
                        print("corner", n, crec[n*16:n*16+16].hex(), crec_bytes(vis.corner[n]).hex())
            tot["crec_bad"] += bad
            frec = r["out"][1]
            for k, rec in enumerate(vis.drawn[:62]):
                exp = struct.pack(">LBBBBBBBBhhhhl", rec["id"] & 0xffffffff, rec["face"], rec["col"] & 0xff,
                                  rec["x"], rec["y"], rec["z"], rec["shade"], rec["near"], rec["pc"],
                                  rec["pl"], rec["gb"], rec["gc"], rec["face"], 0)
                if frec[k * 64:k * 64 + 20] != exp[:20]:
                    tot["frec_bad"] += 1
            if "lines" in stages:
                rl = res[1]
                tot["lines_cyc"] += rl["cycles"]
                a_eh, a_ev = rl["out"][2], rl["out"][3]
                L = Lines(cam, world, vis.corner, vis.drawn, vis, K=6, region=region)
                m_eh, m_ev = L.run()
                X = Lines(cam, world, vis.corner, vis.drawn, vis, K=6, exact=True, region=region)
                x_eh, x_ev = X.run()
                for kind in ("h", "v"):
                    for j in range(j0, j1 + (1 if kind == "h" else 0)):
                        for i in range(i0, i1 + (0 if kind == "h" else 1)):
                            n = j * CW + i
                            A_ = (a_eh if kind == "h" else a_ev)[n]
                            M_ = (m_eh if kind == "h" else m_ev)[n]
                            X_ = (x_eh if kind == "h" else x_ev)[n]
                            J_ = (fr["eh"] if kind == "h" else fr["ev"])[n]
                            tot["edge_bad"] += A_ != M_
                            tot["edge_vs_exact"] += A_ != X_
                            tot["edge_vs_js"] += A_ != J_
                            tot["exact_vs_js"] += X_ != J_
                            tot["edges"] += A_ != 0
                            if A_ != M_ and tot["edge_bad"] <= 3:
                                print("edge", kind, i, j, A_, M_)
            if "tiles" in stages:
                rt = res[2]
                tot["tiles_cyc"] += rt["cycles"]
                ntA, ntB = rt["out"][4], rt["out"][5]
                tl, _ = tiles(vis.corner, m_eh, m_ev, region)
                exp = nt_words(tl, lut)
                for (ti, tj), (A_, B_) in exp.items():
                    k = tj * CW + ti
                    gotA = struct.unpack_from(">H", ntA, k * 2)[0]; gotB = struct.unpack_from(">H", ntB, k * 2)[0]
                    if (gotA, gotB) != (A_, B_):
                        tot["nt_bad"] += 1
                        if tot["nt_bad"] <= 3:
                            print("tile", ti, tj, hex(gotA), hex(A_), hex(gotB), hex(B_))
            for k_, v_ in prof.items():
                tot["p_" + k_] = tot.get("p_" + k_, 0) + v_
            if a.png and "tiles" in stages and fi in PNG_FRAMES:
                fb = render_nt({(ti, tj): (struct.unpack_from(">H", ntA, (tj * CW + ti) * 2)[0],
                                           struct.unpack_from(">H", ntB, (tj * CW + ti) * 2)[0])
                                for tj in range(j0, j1) for ti in range(i0, i1)}, canon)
                PICS.setdefault(fi, {})[view] = (fb, region)
                if view == "32x20":
                    js = js_corners(fr, cam, world)
                    import frame_check
                    wd = {(x, y, z): data["map"][x + N * (y + N * z)] for z in range(N) for y in range(N) for x in range(N)}
                    W = frame_check.Frame(fr, wd, 6)
                    w_eh, w_ev, _ = W.run_py(False)
                    tlw, _ = tiles(js, w_eh, w_ev)
                    PICS[fi]["walks"] = (render(tlw), FULL)
                    PICS[fi]["js"] = ([v & 31 for v in fr["fb"]], FULL)
        nf = len(frames)
        RESULTS[view] = {k: v / nf for k, v in tot.items()}
        for k_ in sorted([k for k in tot if k.startswith("p_")], key=lambda k: -tot[k]):
            print(f"   {k_[2:]:<14}{tot[k_]/nf:>10,.0f}")
        print(f"{view}: vis {tot['vis_cyc']/nf:,.0f} cycles ({tot['vis_cyc']/nf/SUB_HZ*1e3:.1f} ms); "
              f"corner records wrong vs model {tot['crec_bad']}, face records wrong {tot['frec_bad']}")
        if "tiles" in stages:
            print(f"{view}: tiles {tot['tiles_cyc']/nf:,.0f} cycles ({tot['tiles_cyc']/nf/SUB_HZ*1e3:.1f} ms sub, "
                  f"{tot['tiles_cyc']/nf/MAIN_HZ*1e3:.1f} ms main); tiles wrong vs model {tot['nt_bad']}")
        if "lines" in stages:
            e = max(1, tot["edges"])  # noqa
            print(f"{view}: lines {tot['lines_cyc']/nf:,.0f} cycles ({tot['lines_cyc']/nf/SUB_HZ*1e3:.1f} ms); "
                  f"{tot['edges']/nf:.0f} edges a frame; sides wrong vs model {tot['edge_bad']}, "
                  f"vs exact {100*tot['edge_vs_exact']/e:.2f}%, vs JS {100*tot['edge_vs_js']/e:.2f}% "
                  f"(exact vs JS {100*tot['exact_vs_js']/e:.2f}%)")
    finish(a)


def finish(a):
    (BUILD / "pipe_results.json").write_text(json.dumps(RESULTS, indent=1))
    if a.png and PICS:
        out = Path(a.png); out.mkdir(parents=True, exist_ok=True)
        for fi, P in PICS.items():
            if all(k in P for k in ("js", "walks", "32x20")):
                side_by_side(out / f"frame{fi:02d}_js_walks_lines.png",
                             [window_rows(P[k][0], "32x20") for k in ("js", "walks", "32x20")])
            views = [v for v in ("32x20", "28x16", "32x16") if v in P]
            if len(views) > 1:
                side_by_side(out / f"frame{fi:02d}_views.png", [window_rows(P[v][0], v) for v in views])
        print("pictures in", out)


if __name__ == "__main__":
    main()
