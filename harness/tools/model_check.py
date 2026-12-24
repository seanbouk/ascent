"""Check the Python pipeline model against the JS prototype (no 68000 involved).

Run: python3 harness/tools/model_check.py [frames]
"""
import json, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from pipeline import *

BUILD = Path(__file__).resolve().parents[1] / "build"


def main():
    data = json.loads((BUILD / "full.json").read_text())
    world = World(data["map"])
    frames = data["frames"][:int(sys.argv[1])] if len(sys.argv) > 1 else data["frames"]
    agg = {}
    def add(k, v):
        agg[k] = agg.get(k, 0) + v
    for fr in frames:
        cam = Cam(fr)
        vis = Vis(cam, world).run(fr["events"])
        js = js_corners(fr, cam, world)
        bad = sum(1 for n in range(CW * CH) if vis.corner[n] is None or vis.corner[n]["key"] != js[n]["key"])
        add("corner_key_diff", bad)
        for k, v in vis.st.items():
            add("vis_" + k, v)
        for label, corners in (("ours", vis.corner), ("jscorners", js)):
            for exact in (False, True):
                L = Lines(cam, world, corners, vis.drawn, vis, K=6, exact=exact)
                eh, ev = L.run()
                d = sum(1 for n in range(CW * CH) if (n % CW < 36 and eh[n] != fr["eh"][n]) or (n // CW < 24 and ev[n] != fr["ev"][n]))
                add(f"lines_{label}_{'exact' if exact else 'k6'}_vs_js", d)
                if label == "ours" and not exact:
                    for k, v in L.st.items():
                        add("lines_" + k, v)
                    tl, tst = tiles(corners, eh, ev)
                    fb = render(tl)
                    px = sum(1 for y in range(16, 176) for x in range(16, 272) if fb[y * 288 + x] != (fr["fb"][y * 288 + x] & 31))
                    add("render_px_diff", px)
                    for k, v in tst.items():
                        add("tiles_" + k, v)
        # tiles from the JS's own corners and edges, to isolate the tile stage
        tl, _ = tiles(js, fr["eh"], fr["ev"])
        fb = render(tl)
        add("tiles_js_inputs_px_diff", sum(1 for y in range(16, 176) for x in range(16, 272) if fb[y * 288 + x] != (fr["fb"][y * 288 + x] & 31)))
        add("js_edges", sum(1 for n in range(CW * CH) if (n % CW < 36 and fr["eh"][n]) or (n // CW < 24 and fr["ev"][n])))
    nf = len(frames)
    for k, v in agg.items():
        print(f"{k:<32}{v/nf:>12.1f} a frame")
    print(f"(view has {256*160} pixels)")


main()
