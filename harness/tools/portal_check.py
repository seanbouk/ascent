"""Run the portal kernels (kernels/portal.s) and check them against the model.

For each exported frame: front end (fe_frame), back end (be_frame) and tile
emission (t2_frame) run in one Moira process; each stage's output is checked
bit for bit against tools/portal.py. Prints cycles per stage and the profile,
and can write pictures (JS reference, old pipeline, portal + tiles).

Run inside WSL after build.sh:
  python3 harness/tools/portal_check.py [--frames N] [--png DIR]
"""
import argparse, json, os, struct, subprocess, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import pipeline as PL
from portal import *

HERE = Path(__file__).resolve().parents[1]
BUILD = HERE / "build"
TOOL = os.path.expanduser(os.environ.get("M68KCALL", "~/ascent-harness/bin/m68kcall"))
FP, BOXES, QUADS, VERTS, POLYS, OWN, EH, EV, NTA, NTB, LUTA = (0x4000, 0x8000, 0x8200, 0xB000, 0x10000, 0x14000,
                                                            0x15000, 0x15400, 0x16000, 0x16800, 0x1F000)
SUB_HZ, MAIN_HZ = 12.5e6, 7.67e6
STAGE = {"fe": "front end", "be": "back end", "t2": "tiles"}


def level_blobs(L):
    bx = bytearray()
    for bi, b in enumerate(L["boxes"]):
        qs = [q["index"] for q in L["quads"] if q["box"] == bi]
        assert qs == list(range(qs[0], qs[0] + len(qs)))
        bx += struct.pack(">8h", *(v * 256 for v in b), qs[0], len(qs))
    qd = bytearray()
    for q in L["quads"]:
        a = q["axis"]; u, v = (a + 1) % 3, (a + 2) % 3; r = q["rect"]
        qd += struct.pack(">BBbBhhhhhh4hhhBBh", 1 if q["kind"] == "portal" else 0, q["face"], q["normal"],
                          q.get("colour", 0), q["plane"] * 256, a * 2, u * 2, v * 2, (r[0] + r[1]) * 128,
                          (r[2] + r[3]) * 128, *q["verts"], q.get("to", 0), q["index"], q["plane"], 0, 0)
    vt = b"".join(struct.pack(">3h", *v) for v in L["vertices"])
    return bytes(bx), bytes(qd), vt


def fp_block(cam, nbox):
    b = bytearray(512)
    struct.pack_into(">3hH9hh", b, 0, *cam.P, 1, *cam.R, *cam.U, *cam.F, nbox)
    for f in range(6):
        struct.pack_into(">9l", b, 256 + f * 36, *PL.THRS[f])
    return bytes(b)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--frames", type=int, default=0)
    ap.add_argument("--png", default="")
    a = ap.parse_args()
    src, out = HERE / "kernels" / "portal.s", BUILD / "portal.bin"
    if not out.exists() or out.stat().st_mtime < src.stat().st_mtime:
        sys.exit("portal.bin is older than portal.s: build first")
    L = load_level()
    full = json.loads((BUILD / "full.json").read_text())
    lut, canon = PL.build_lut()
    (BUILD / "pipe_lut.bin").write_bytes(struct.pack(">2048H", *lut))
    bx, qd, vt = level_blobs(L)
    for n_, d_ in (("portal_boxes.bin", bx), ("portal_quads.bin", qd), ("portal_verts.bin", vt)):
        (BUILD / n_).write_bytes(d_)
    cams = L["cameras"][:a.frames] if a.frames else L["cameras"]
    tot = dict(fe=0, be=0, t2=0, poly_bad=0, own_bad=0, side_bad=0, nt_bad=0, polys=0)
    prof = {}
    pics = {}
    for fi, c in enumerate(cams):
        cam = Cam(c)
        fpb = BUILD / "portal_fp.bin"
        fpb.write_bytes(fp_block(cam, len(L["boxes"])))
        args = [TOOL, "--profile", "--mem", f"{fpb}@{FP:#x}", "--mem", f"{BUILD/'portal_boxes.bin'}@{BOXES:#x}",
                "--mem", f"{BUILD/'portal_quads.bin'}@{QUADS:#x}", "--mem", f"{BUILD/'portal_verts.bin'}@{VERTS:#x}",
                "--mem", f"{BUILD/'pipe_lut.bin'}@{LUTA:#x}",
                "--out", f"{FP:x}:40", "--out", f"{POLYS:x}:{128*80:x}", "--out", f"{OWN:x}:{925*2:x}",
                "--out", f"{EH:x}:{925:x}", "--out", f"{EV:x}:{925:x}", "--out", f"{NTA:x}:{925*2:x}",
                "--out", f"{NTB:x}:{925*2:x}", str(BUILD / "portal.bin"), str(BUILD / "portal.sym"), "fe_frame"]
        p = subprocess.run(args, input="!fe_frame\n!be_frame\n!t2_frame\n", capture_output=True, text=True, check=True)
        res = []
        for ln in p.stdout.splitlines():
            head, tail = ln.split("|")
            res.append((int(head.split()[0]) - 16, [bytes.fromhex(x) for x in tail.split()]))
        for ln in p.stderr.splitlines():
            _, name, cy = ln.split()
            prof[name] = prof.get(name, 0) + int(cy)
        tot["fe"] += res[0][0]; tot["be"] += res[1][0]; tot["t2"] += res[2][0]
        fe = FrontEnd(L, cam).run()
        be = BackEnd(fe.polys).run()
        tl, _ = tiles2(be, fe.polys)
        nt = PL.nt_words(tl, lut)
        outs = res[2][1]
        npoly = struct.unpack_from(">h", outs[0], 28)[0]
        tot["polys"] += npoly
        if npoly != len(fe.polys):
            tot["poly_bad"] += abs(npoly - len(fe.polys))
            print("frame", fi, "polygons", npoly, "model", len(fe.polys))
        for k, P in enumerate(fe.polys[:npoly]):
            blob = outs[1][k * 80:(k + 1) * 80]
            cnt = struct.unpack_from(">h", blob, 0)[0]
            vs = [struct.unpack_from(">hh", blob, 2 + 4 * i) for i in range(cnt)]
            hdr = (blob[66], blob[67], struct.unpack_from(">L", blob, 68)[0], struct.unpack_from(">h", blob, 72)[0])
            if vs != [tuple(v) for v in P["verts"]] or hdr != (P["colour"], P["shade"], P["id"] & 0xffffffff, P["quad"]):
                tot["poly_bad"] += 1
                if tot["poly_bad"] <= 3:
                    print("poly", fi, k, vs, P["verts"], hdr, (P["colour"], P["shade"], hex(P["id"]), P["quad"]))
        own = [struct.unpack_from(">h", outs[2], 2 * k)[0] for k in range(925)]
        exp = [0 if o is None else o + 1 for o in be.owner]
        tot["own_bad"] += sum(1 for x, y in zip(own, exp) if x != y)
        bads = [k for k in range(925) if outs[3][k] != be.eh[k] or outs[4][k] != be.ev[k]]
        tot["side_bad"] += len(bads)
        for k in bads[:4]:
            if tot["side_bad"] - len(bads) < 4:
                print("side", k % 37, k // 37, "asm h/v", outs[3][k], outs[4][k], "model", be.eh[k], be.ev[k],
                      "owners", be.owner[k], be.owner[k + 1] if k % 37 < 36 else '-', be.owner[k + 37] if k < 888 else '-')
        for (ti, tj), (A_, B_) in nt.items():
            k = tj * 37 + ti
            if (struct.unpack_from(">H", outs[5], 2 * k)[0], struct.unpack_from(">H", outs[6], 2 * k)[0]) != (A_, B_):
                tot["nt_bad"] += 1
        if a.png and fi in (0, 6, 12, 18):
            ntw = {(ti, tj): (struct.unpack_from(">H", outs[5], 2 * (tj * 37 + ti))[0],
                              struct.unpack_from(">H", outs[6], 2 * (tj * 37 + ti))[0])
                   for tj in range(24) for ti in range(36)}
            pics[fi] = PL.render_nt(ntw, canon)
    n = len(cams)
    print(f"{n} frames, {tot['polys']/n:.1f} polygons a frame")
    for st in ("fe", "be", "t2"):
        print(f"{STAGE[st]:<10}{tot[st]/n:>11,.0f} cycles {tot[st]/n/SUB_HZ*1e3:>6.1f} ms sub"
              + (f" ({tot[st]/n/MAIN_HZ*1e3:.1f} ms main)" if st == "t2" else ""))
    print(f"wrong vs model: polygons {tot['poly_bad']}, corner owners {tot['own_bad']}, sides {tot['side_bad']}, "
          f"tiles {tot['nt_bad']}")
    for k in sorted(prof, key=lambda k: -prof[k])[:24]:
        print(f"   {k:<14}{prof[k]/n:>10,.0f}")
    (BUILD / "portal_results.json").write_text(json.dumps({k: v / n for k, v in tot.items()}))
    if pics:
        import pickle
        (BUILD / "portal_pics.pkl").write_bytes(pickle.dumps(pics))


if __name__ == "__main__":
    main()
