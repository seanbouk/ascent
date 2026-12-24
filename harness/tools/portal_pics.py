"""Side-by-side pictures: JS reference | old pipeline | portal + tiles.

The old pipeline picture comes from the Python model of pipe.s (bit-exact
with it); the portal picture is decoded from portal.s's own nametables
(saved by portal_check.py --png). Writes private/compare/portal_frameNN.png.
Run: python3 harness/tools/portal_pics.py
"""
import json, pickle, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import pipeline as PL

ROOT = Path(__file__).resolve().parents[2]
B = ROOT / "harness" / "build"
full = json.loads((B / "full.json").read_text())
world = PL.World(full["map"])
pics = pickle.loads((B / "portal_pics.pkl").read_bytes())
out = ROOT / "private" / "compare"
out.mkdir(parents=True, exist_ok=True)
for fi, pfb in sorted(pics.items()):
    fr = full["frames"][fi]
    cam = PL.Cam(fr)
    vis = PL.Vis(cam, world).run(fr["events"])
    eh, ev = PL.Lines(cam, world, vis.corner, vis.drawn, vis, K=6).run()
    old = PL.render(PL.tiles(vis.corner, eh, ev)[0])
    panels = [PL.fb_rows([v & 31 for v in fr["fb"]]), PL.fb_rows(old), PL.fb_rows(pfb)]
    rows = [list(r) for r in panels[0]]
    for p in panels[1:]:
        for k, r in enumerate(p):
            rows[k].extend([24, 24, 24] * 8 + list(r))
    PL.write_png(out / f"portal_frame{fi:02d}.png", len(rows[0]) // 3, len(rows), rows)
    print("wrote", out / f"portal_frame{fi:02d}.png")
