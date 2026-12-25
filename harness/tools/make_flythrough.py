"""Comparison fly-through video of the renderers, on the same cameras.

Panels (columns):
  1. Original design: the JS prototype's own picture (block world, edge tiles,
     reuse on), captured through playwright. The 68000 pipeline matched it
     within 0.65% of pixels.
  2. Portal world + tiles: the Python model (tools/portal.py, bit-exact with
     kernels/portal.s).
  3. Portal world + flat-shaded bitmap: harness/bitmap/tools/bm_model.py
     (bit-exact with its filler), fed by the portal front end model.
Rows:
  top     each panel updates only at its measured whole-frame sub-CPU rate on
          PAL: a picture is held until the next one would be ready
  bottom  the same at a full 25fps, to judge the look regardless of speed

Camera: the prototype's autopilot, sampled at 50Hz (the video shows every
second sample, 25fps). Change the RATES table as the numbers improve and
rerun; the capture and the model renders are cached in harness/build.

Run (Windows Python, needs playwright, numpy, PIL, ffmpeg on PATH):
  python harness/tools/make_flythrough.py [--seconds 25] [--fresh]
Writes private/compare/flythrough.mp4 (and flythrough.gif if under 20MB).
"""
import argparse, base64, json, pickle, subprocess, sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BUILD = ROOT / "harness" / "build"
OUT = ROOT / "private" / "compare"
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "harness" / "bitmap" / "tools"))

SUB_HZ = 12.5e6
# whole-frame sub-CPU cycles a frame, measured on Moira (zero wait states), 19 frames
RATES = [
    ("Original design (blocks)", 1_920_000 + 1_931_000 + 1_064_000,
     "measured: visibility 1.92M + walk edges 1.93M + tiles 1.06M"),
    ("Portal world + tiles", 1_080_000 + 1_094_000 + 834_000,
     "measured: front end 1.08M + back end 1.09M + tiles 0.83M"),
    ("Portal world + bitmap", 1_080_000 + 571_000,
     "measured: front end 1.08M + tuned fill 0.57M (DMA is on the main CPU)"),
]
VIDEO_FPS = 25
SCALE = 2

LV = [0, 52, 87, 116, 144, 172, 206, 255]
PAL = [['001', '111', '211', '321', '431', '532', '642', '763'],
       ['001', '011', '012', '023', '133', '144', '255', '476'],
       ['001', '101', '201', '312', '412', '522', '633', '754'],
       ['000', '112', '334', '667', '711', '750', '777', '223']]
JS_RGB = np.array([[LV[int(ch)] for ch in c] for p in PAL for c in p] + [[0, 0, 0]] * 32, dtype=np.uint8)

JS_CAPTURE = """async ([n, warm]) => {const T = __t; T.o.bots = false; T.o.reuse = true; T.knob(1, 16);
 if (warm) { for (let k = 0; k < 3; k++) { T.mv(1/50); T.render(); } }
 const fbs = new Uint8Array(n * 40960), cams = [];
 for (let s = 0; s < n; s++) {
  for (let h = 0; h < 2; h++) { T.mv(1/50); T.render(); }      // 50Hz samples, keep every second
  cams.push({p: [...T.cam.p], r: [...T.cam.r], u: [...T.cam.u], f: [...T.cam.f]});
  for (let y = 0; y < 160; y++) for (let x = 0; x < 256; x++) fbs[s * 40960 + y * 256 + x] = T.fb[(16 + y) * 288 + 16 + x] & 31;
 }
 let bin = ''; for (let i = 0; i < fbs.length; i += 32768) bin += String.fromCharCode.apply(null, fbs.subarray(i, i + 32768));
 return {fb: btoa(bin), cams}}"""


def capture(frames):
    """JS pictures and cameras at 25fps (every second 50Hz autopilot step)."""
    from playwright.sync_api import sync_playwright
    html = (ROOT / "prototype" / "index.html").read_text(encoding="utf-8")
    a = "window.__t={off,"
    assert html.count(a) == 1
    html = html.replace(a, "window.__t={fb,mv:move,off,")
    fbs, cams = [], []
    with sync_playwright() as p:
        br = p.chromium.launch(channel="chrome")
        pg = br.new_page()
        pg.route("**/proto.html", lambda r: r.fulfill(body=html, content_type="text/html"))
        pg.goto("http://proto.local/proto.html", wait_until="domcontentloaded")
        pg.wait_for_timeout(300)
        done = 0
        while done < frames:
            n = min(100, frames - done)
            r = pg.evaluate(JS_CAPTURE, [n, done == 0])
            raw = np.frombuffer(base64.b64decode(r["fb"]), dtype=np.uint8).reshape(n, 160, 256)
            fbs.append(raw); cams += r["cams"]
            done += n
            print(f"  captured {done}/{frames}", flush=True)
        br.close()
    return np.concatenate(fbs), cams


def portal_frames(cams):
    """Portal + tiles (RGB) and portal + bitmap (RGB) for every camera."""
    import pipeline as PL
    import portal as PT
    import bm_model as BM
    L = PT.load_level()
    lut, canon = PL.build_lut()
    tiles_rgb, bm_rgb = [], []
    BMPAL = np.array(BM.BM_RGB, dtype=np.uint8)
    screen = [(0, 0), (256, 0), (256, 160), (0, 160)]
    for k, c in enumerate(cams):
        cam = PT.Cam(c)
        fe = PT.FrontEnd(L, cam).run()
        be = PT.BackEnd(fe.polys).run()
        tl, _ = PT.tiles2(be, fe.polys)
        fb = np.array(PL.render_nt(PL.nt_words(tl, lut), canon), dtype=np.uint8).reshape(192, 288)[16:176, 16:272]
        tiles_rgb.append(JS_RGB[fb])
        polys = []
        for p in sorted(fe.polys, key=lambda q: q["order"]):           # as bm_model.export_frames does
            pts = BM.dedupe([((x - 256) / 16, (y - 256) / 16) for x, y in p["verts"]])
            if not pts:
                continue
            cp = BM.clip2(BM.cw(pts), screen)
            fp = BM.finish(BM.to_fixed(cp)) if cp else None
            if fp:
                polys.append((BM.colour_index(p["colour"] - 1, p["shade"]), fp))
        bm = np.frombuffer(bytes(BM.fill_polys(polys[::-1], False)), dtype=np.uint8).reshape(160, 256)[:, :128]
        nib = np.empty((160, 256), dtype=np.uint8)
        nib[:, 0::2] = bm >> 4
        nib[:, 1::2] = bm & 15
        bm_rgb.append(BMPAL[nib])
        if k % 50 == 0:
            print(f"  models {k}/{len(cams)}", flush=True)
    return np.stack(tiles_rgb), np.stack(bm_rgb)


def font(size, bold=False):
    for name in (("arialbd.ttf" if bold else "arial.ttf"), "segoeui.ttf", "DejaVuSans.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default()


def layout():
    pw, ph = 256 * SCALE, 160 * SCALE
    m, gap, title, rowbar, head = 16, 16, 30, 34, 46
    W = m * 2 + pw * 3 + gap * 2
    H = head + (rowbar + title + ph + m) * 2
    W += W & 1; H += H & 1
    bg = Image.new("RGB", (W, H), (18, 20, 24))
    d = ImageDraw.Draw(bg)
    d.text((m, 12), "Ascent renderers, side by side: the prototype's autopilot, the same cameras in every panel",
           fill=(240, 236, 220), font=font(22, True))
    boxes = []
    y = head
    for row in range(2):
        label = ("Top row: MEASURED SPEED. Each panel updates only at its measured whole-frame sub-CPU rate (PAL, "
                 "12.5MHz) and holds its picture until the next would be ready." if row == 0 else
                 "Bottom row: LOOK ONLY, every panel at 25fps regardless of speed.")
        d.rectangle([0, y, W, y + rowbar - 6], fill=(40, 46, 56) if row == 0 else (30, 52, 46))
        d.text((m, y + 5), label, fill=(240, 200, 90) if row == 0 else (150, 220, 170), font=font(18, True))
        y += rowbar
        for col, (name, cyc, src) in enumerate(RATES):
            x = m + col * (pw + gap)
            fps = SUB_HZ / cyc
            t = f"{name}: {fps:.1f} fps ({cyc / SUB_HZ * 1e3:.0f} ms)" if row == 0 else f"{name}: at 25 fps"
            d.text((x, y + 4), t, fill=(235, 235, 235), font=font(18))
            boxes.append((x, y + title))
        y += title + ph + m
    return bg, boxes


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seconds", type=float, default=25)
    ap.add_argument("--fresh", action="store_true")
    a = ap.parse_args()
    frames = int(a.seconds * VIDEO_FPS)
    cache = BUILD / "flythrough_cache.pkl"
    if cache.exists() and not a.fresh:
        js, cams, tiles, bmp = pickle.loads(cache.read_bytes())
        if len(cams) < frames:
            sys.exit(f"cache has {len(cams)} frames; rerun with --fresh")
    else:
        print("capturing the prototype...")
        js_idx, cams = capture(frames)
        js = JS_RGB[js_idx]
        print("running the portal models...")
        tiles, bmp = portal_frames(cams)
        cache.write_bytes(pickle.dumps((js, cams, tiles, bmp)))
    panels = [js, tiles, bmp]
    bg, boxes = layout()
    base = np.array(bg)
    H, W = base.shape[:2]
    OUT.mkdir(parents=True, exist_ok=True)
    mp4 = OUT / "flythrough.mp4"
    ff = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
                           "-s", f"{W}x{H}", "-r", str(VIDEO_FPS), "-i", "-", "-c:v", "libx264", "-preset", "slow",
                           "-crf", "18", "-pix_fmt", "yuv420p", str(mp4)], stdin=subprocess.PIPE)
    periods = [cyc / SUB_HZ for _, cyc, _ in RATES]
    for k in range(frames):
        t = k / VIDEO_FPS
        img = base.copy()
        for col in range(3):
            # top: the newest picture that would be finished by now. Picture m starts at
            # m*T with the camera at that moment and is ready at (m+1)*T.
            m = max(0, int(t / periods[col]) - 1)
            src = min(frames - 1, round(m * periods[col] * VIDEO_FPS))
            for row, idx in ((0, src), (1, k)):
                x, y = boxes[row * 3 + col]
                pic = panels[col][idx].repeat(SCALE, 0).repeat(SCALE, 1)
                img[y:y + pic.shape[0], x:x + pic.shape[1]] = pic
        ff.stdin.write(img.tobytes())
    ff.stdin.close()
    ff.wait()
    print("wrote", mp4, f"({mp4.stat().st_size / 1e6:.1f} MB)")
    gif = OUT / "flythrough.gif"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(mp4), "-vf",
                    "fps=12.5,scale=iw/2:-1:flags=neighbor,split[a][b];[a]palettegen=max_colors=64[p];[b][p]paletteuse=dither=none",
                    str(gif)], check=True)
    size = gif.stat().st_size / 1e6
    if size > 20:
        gif.unlink()
        print(f"GIF would be {size:.1f} MB (over 20MB): not kept")
    else:
        print("wrote", gif, f"({size:.1f} MB)")
    for (name, cyc, src) in RATES:
        print(f"  {name}: {SUB_HZ / cyc:.2f} fps, {cyc / SUB_HZ * 1e3:.0f} ms ({src})")


if __name__ == "__main__":
    main()
