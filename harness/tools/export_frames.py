"""Export whole frames from the JS prototype for the frame-level edge pass.

For sampled frames of the autopilot flight this records what the visibility
stage hands to the edge stage, and what the edge stage produced:
  camera position and axes; per corner (37x25): face, plane coordinate,
  surface id, colour, shade and block key; and the prototype's eh/ev arrays
  (the crossing pixel on every horizontal and vertical tile side, 0 = no edge).
Also writes the map once.

Run: python harness/tools/export_frames.py [frames] [every]
Writes harness/build/frames.json.
"""
import asyncio, json, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / "prototype" / "index.html"
OUT = ROOT / "harness" / "build"
FRAMES = int(sys.argv[1]) if len(sys.argv) > 1 else 150
EVERY = int(sys.argv[2]) if len(sys.argv) > 2 else 8

PATCHES = [("window.__t={off,", "window.__t={cF,cC,cP,cS,map,off,")]

JS = """([frames,every])=>{const T=__t;T.o.bots=false;T.o.reuse=true;T.knob(1,16);
 const A=x=>Array.from(x),out={map:A(T.map),frames:[]};
 for(let n=0;n<frames+3;n++){for(let q=0;q<5;q++)T.step();T.render();
  if(n<3||(n-3)%every)continue;
  out.frames.push({p:[...T.cam.p],r:[...T.cam.r],u:[...T.cam.u],f:[...T.cam.f],
   cF:A(T.cF),cC:A(T.cC),cI:A(T.cI),cP:A(T.cP),cS:A(T.cS),cK:A(T.cK),eh:A(T.eh),ev:A(T.ev)})}
 return out}"""


async def main():
    from playwright.async_api import async_playwright
    html = PAGE.read_text(encoding="utf-8")
    for a, b in PATCHES:
        assert html.count(a) == 1, a
        html = html.replace(a, b)
    async with async_playwright() as p:
        br = await p.chromium.launch(channel="chrome")
        pg = await br.new_page(viewport={"width": 400, "height": 860})
        pg.on("pageerror", lambda e: print("ERR", e))
        await pg.route("**/proto.html", lambda r: r.fulfill(body=html, content_type="text/html"))
        await pg.goto("http://proto.local/proto.html", wait_until="domcontentloaded")
        await pg.wait_for_timeout(300)
        r = await pg.evaluate(JS, [FRAMES, EVERY])
        await br.close()
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "frames.json").write_text(json.dumps(r))
    fr = r["frames"]
    edges = sum(sum(1 for v in f["eh"] + f["ev"] if v) for f in fr)
    print(f"{len(fr)} frames sampled, {edges/len(fr):.0f} edges a frame")

asyncio.run(main())
