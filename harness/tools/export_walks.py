"""Export whole extent() walks from the JS prototype, with the surfaces they test.

For sampled frames of the autopilot flight this records every extent() call
(the walk along a tile side that finds where a corner's surface ends): its
inputs, the starting cell and step directions the JS chose, and its result.
It also dumps, for that frame, the surface id of every (cell, face) in the map,
so the 68000 walk can test surfaces with a table lookup.

Run: python harness/tools/export_walks.py [frames] [every]
Writes harness/build/walks.json.
"""
import asyncio, json, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / "prototype" / "index.html"
OUT = ROOT / "harness" / "build"
FRAMES = int(sys.argv[1]) if len(sys.argv) > 1 else 150
EVERY = int(sys.argv[2]) if len(sys.argv) > 2 else 8

PATCHES = [
    ("function extent(k,D1,D2){",
     "window.__SA=(x,y,z,f)=>{cell[0]=x;cell[1]=y;cell[2]=z;return surfAt(f)};"
     "function extent(k,D1,D2){const _r=extent0(k,D1,D2);if(window.__RX)window.__X.push("
     "[cF[k],cC[k],cI[k],...D1,...D2,...cam.p,...window.__RXc,_r,window.__RXn]);return _r}\n"
     "function extent0(k,D1,D2){window.__RXn=0;"),
    ("dir[q]=Math.sign(((D2[q]-D1[q])*D1[a]-D1[q]*(D2[a]-D1[a]))*pl)}",
     "dir[q]=Math.sign(((D2[q]-D1[q])*D1[a]-D1[q]*(D2[a]-D1[a]))*pl)}"
     "if(window.__RX)window.__RXc=[cell[0],cell[1],cell[2],dir[0],dir[1],dir[2]];"),
    ("if(bs>=1)return 1;cell[ba]+=dir[ba];",
     "if(bs>=1)return 1;cell[ba]+=dir[ba];window.__RXn++;"),
]

JS = """([frames,every])=>{const T=__t,N=24;T.o.bots=false;T.o.reuse=true;T.knob(1,16);
 const out=[];
 for(let n=0;n<frames+3;n++){for(let q=0;q<5;q++)T.step();const rec=n>=3&&(n-3)%every===0;
  window.__X=[];window.__RX=rec;T.render();window.__RX=false;
  if(!rec)continue;
  const tab=new Array(6*N*N*N);let i=0;
  for(let f=0;f<6;f++)for(let z=0;z<N;z++)for(let y=0;y<N;y++)for(let x=0;x<N;x++)tab[i++]=window.__SA(x,y,z,f);
  out.push({calls:window.__X,table:tab});}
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
    (OUT / "walks.json").write_text(json.dumps(r))
    calls = sum(len(f["calls"]) for f in r)
    print(f"{len(r)} frames sampled, {calls} extent calls ({calls/len(r):.0f} a frame)")

asyncio.run(main())
