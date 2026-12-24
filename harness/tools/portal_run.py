"""Run the portal model on every exported frame: stats, pictures, and the
front end's output for the bitmap back end.

Run: python harness/tools/portal_run.py
Writes harness/data/portal_frames.json and prints a summary.
"""
import json, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import pipeline as PL
from portal import *


def main():
    L = load_level()
    full = json.loads((ROOT / "harness" / "build" / "full.json").read_text())
    lut, canon = PL.build_lut()
    agg, frames_out = {}, []
    def add(k, v):
        agg[k] = agg.get(k, 0) + v
    for fi, c in enumerate(L["cameras"]):
        cam = Cam(c)
        fe = FrontEnd(L, cam).run()
        be = BackEnd(fe.polys).run()
        tl, tst = tiles2(be, fe.polys)
        fb = PL.render_nt(PL.nt_words(tl, lut), canon)
        ref = [v & 31 for v in full["frames"][fi]["fb"]]
        add("px_vs_js", sum(1 for y in range(16, 176) for x in range(16, 272) if fb[y * 288 + x] != ref[y * 288 + x]))
        for k, v in fe.st.items(): add("fe_" + k, v)
        for k, v in be.st.items(): add("be_" + k, v)
        for k, v in tst.items(): add("t_" + k, v)
        add("poly_verts", sum(len(p["verts"]) for p in fe.polys))
        frames_out.append(dict(camera=fi, polygons=[dict(order=p["order"], verts=p["verts"], colour=p["colour"],
                                                          shade=p["shade"], id=p["id"], quad=p["quad"])
                                                     for p in fe.polys]))
    n = len(L["cameras"])
    for k, v in agg.items():
        print(f"{k:<26}{v/n:>10.1f} a frame")
    out = dict(format="portal_frames v1", notes=(
        "Per exported frame (same order as portal_level.json cameras): the front end's polygons, "
        "front to back (order 0 is nearest; later polygons never cover earlier ones). verts: clockwise "
        "on screen (y down), integer 1/16-pixel units in the 288x192 render space (the 256x160 view is "
        "x 256..4352, y 256..2816 in these units; corner (i,j) of the tile grid is at (128i,128j)). "
        "colour: palette 1..3; shade: level 0..7; id: surface id (equal ids = one surface, no edge "
        "between); quad: index into portal_level.json quads."), frames=frames_out)
    (ROOT / "harness" / "data" / "portal_frames.json").write_text(json.dumps(out))


if __name__ == "__main__":
    main()
