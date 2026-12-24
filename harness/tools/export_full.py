"""Export whole frames for the full-pipeline variants (visibility, edges, tiles).

For sampled frames of the autopilot flight this records, in order, every face
the reuse pass drew (drawFace) and every ray it cast (probe), plus the
results: the corner grid, the prototype's eh/ev, its depth buffer and its
framebuffer (palette indices, before sprites; bots are off).

Run: python harness/tools/export_full.py [frames] [every]
Writes harness/build/full.json.
"""
import asyncio, json, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / "prototype" / "index.html"
OUT = ROOT / "harness" / "build"
FRAMES = int(sys.argv[1]) if len(sys.argv) > 1 else 150
EVERY = int(sys.argv[2]) if len(sys.argv) > 2 else 8

PATCHES = [
    ("window.__t={off,", "window.__t={cF,cC,cP,cS,cT,map,fb,off,"),
    ("function drawFace(e){", "function drawFace(e){if(window.__EV)window.__EV.push([0,e.x,e.y,e.z,e.f]);"),
    ("function probe(i,j){const n=j*CW+i;if(mark[n])return false;cast(SX(i),SY(j));",
     "function probe(i,j){const n=j*CW+i;if(mark[n])return false;cast(SX(i),SY(j));"
     "if(window.__EV)window.__EV.push([1,i,j,hX,hY,hZ,hF]);"),
]

JS = """([frames,every])=>{const T=__t;T.o.bots=false;T.o.reuse=true;T.knob(1,16);
 const A=x=>Array.from(x),out={map:A(T.map),frames:[]};
 for(let n=0;n<frames+3;n++){for(let q=0;q<5;q++)T.step();
  const rec=n>=3&&(n-3)%every===0;window.__EV=rec?[]:null;T.render();
  if(!rec)continue;
  out.frames.push({p:[...T.cam.p],r:[...T.cam.r],u:[...T.cam.u],f:[...T.cam.f],events:window.__EV,
   cF:A(T.cF),cC:A(T.cC),cI:A(T.cI),cP:A(T.cP),cS:A(T.cS),cK:A(T.cK),cT:A(T.cT),
   eh:A(T.eh),ev:A(T.ev),fb:A(T.fb)})}
 window.__EV=null;return out}"""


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
    (OUT / "full.json").write_text(json.dumps(r))
    fr = r["frames"]
    ev = [e for f in fr for e in f["events"]]
    print(f"{len(fr)} frames: {sum(1 for e in ev if e[0]==0)/len(fr):.0f} face draws and "
          f"{sum(1 for e in ev if e[0]==1)/len(fr):.0f} rays a frame")

asyncio.run(main())
