"""Export real edge-crossing inputs from the JS prototype.

Loads prototype/index.html in headless Chrome with two small patches that record:
  - every crossing test inside extent(): D1[q], D1[a], D2[q], D2[a], pl, g
    (F1 = D1q*pl - D1a*g, F2 = D2q*pl - D2a*g, s = F1/(F1-F2))
  - every finished edge from cross(): the final crossAt() value, so the slot
    distribution can be checked
Flies the autopilot at 12 updates a second, like tools/measure_reuse.py.

Setup: pip install playwright (uses the installed Chrome).
Run:   python harness/tools/export_vectors.py [frames]
Writes harness/build/edge_vectors.csv and harness/build/edge_finals.csv.
"""
import asyncio, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / "prototype" / "index.html"
OUT = ROOT / "harness" / "build"
FRAMES = int(sys.argv[1]) if len(sys.argv) > 1 else 150

PATCHES = [
    ("s=F1/(F1-F2);",
     "s=F1/(F1-F2);if(window.__REC)window.__V.push(D1[q],D1[a],D2[q],D2[a],pl,g);"),
    ("if(o.math)return Math.min(3,crossAt(k1,k2,x,y,dx,dy)*4|0)*2+1;",
     "if(o.math){const _s=crossAt(k1,k2,x,y,dx,dy);if(window.__REC)window.__E.push(_s);return Math.min(3,_s*4|0)*2+1}"),
]

JS = """(frames)=>{const T=__t;T.o.bots=false;T.o.reuse=true;T.knob(1,16);
 window.__V=[];window.__E=[];
 for(let n=0;n<frames+3;n++){for(let q=0;q<5;q++)T.step();window.__REC=n>=3;T.render();}
 window.__REC=false;return {v:window.__V,e:window.__E}}"""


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
        r = await pg.evaluate(JS, FRAMES)
        await br.close()
    OUT.mkdir(parents=True, exist_ok=True)
    v = r["v"]
    with open(OUT / "edge_vectors.csv", "w") as f:
        f.write("d1q,d1a,d2q,d2a,pl,g\n")
        for i in range(0, len(v), 6):
            f.write(",".join(repr(x) for x in v[i:i + 6]) + "\n")
    with open(OUT / "edge_finals.csv", "w") as f:
        f.write("s\n")
        for s in r["e"]:
            f.write(repr(s) + "\n")
    print(f"{FRAMES} frames: {len(v)//6} crossing tests, {len(r['e'])} finished edges "
          f"({len(v)//6/FRAMES:.0f} tests and {len(r['e'])/FRAMES:.0f} edges a frame)")

asyncio.run(main())
