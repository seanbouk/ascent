# Design notes

## Picture
- View 32x20 tiles (256x160). "Scroll between updates" renders 36x24 and slides the
  planes during turns, clamped to 16 pixels.
- Surfaces are sampled at tile CORNERS. If a tile's corners agree it is one solid tile.
- If they differ, plane B holds the far colour as a solid tile and plane A holds the near
  colour as an edge tile with transparency. Any near colour can sit over any far colour.
- Edges enter and leave a tile at 1, 3, 5 or 7 pixels along a side: 192 shapes, 52 after
  flips. With 8 shades: 416 edge tiles, 224 seam-line tiles, 8 solid = about 650 (21KB).
  Around 570-600 were seen in use.
- A tile shows two surfaces at most. With three or more, keep the split that loses the
  least colour.
- Palettes: three wall colours of 8 shades, one for robots and HUD.
- Shade is set per block face from distance and direction, never per tile, so shade steps
  land on block edges instead of making tile-shaped stairs.

## Finding surfaces (face reuse)
- Keep a list of visible block faces (about 110). Redraw each exactly every update.
- Cast rays only at corners no known face covers, plus a rotating 1-in-16 spot check.
  If a check finds the wrong face, check its neighbours too.
- On finding a block, also learn its other exposed faces that point at the camera.
- Forget faces unseen for more than 4 updates.
- Doors or destructible walls must update this list when they change.

## Finding edges (arithmetic)
Every edge is where two grid planes meet, so it is a straight line on screen. For planes
axis a at c and axis b at e, with ray direction d and camera p:

    F = d_b * (c - p_a) - d_a * (e - p_b)

F changes linearly along a tile side, so crossing = F1 / (F1 - F2). Walk along the
surface until it ends, from both corners. If both reach past each other, the nearer wins.

## Measurements from the prototype (autopilot, 12 updates a second)
| Method | Rays | Edge sums | Faces | Wrong corners |
|---|---|---|---|---|
| Cast, skipping flat areas | 718 | 642 | 0 | 0.225% |
| Face reuse, 1 in 16 checked | 62 | 633 | 108 | 0.026% |

## Measured cycle counts (harness/, Moira 68000 core, sub CPU RAM assumed zero-wait)
- Edge slot without a divide (compare and subtract): 97 cycles average, 140 worst, no
  errors. DIVU/DIVS versions: 225-235 average. Use the divide-free one everywhere.
- Whole extent() walk as the prototype does it: about 1,860 cycles, 655 walks a frame,
  so about 1.2M cycles (98ms) a frame. About 5x the estimate below, so 25fps does not
  hold with the walk written this way.
- 72% of each walk is setup (12 MULS plus loads). With setup values supplied ready-made
  the walk is 514 cycles (27ms a frame). Next: compute the D*pl and D*g products once per
  corner and surface and share them between neighbouring sides, stepping F by constant
  adds. This is also the cheap way into "follow each edge line once".
- Camera in 8.8 fixed point, ray directions s1.14: distances are exact and F is an exact
  long from one muls.w. Snapping the camera to 1/256 block moves 1.7-2.7% of slots
  against the JS floats; use one snapped camera everywhere.
- Whole-frame edge pass with setup shared per corner (harness/kernels/frame.s, every
  cycle counted, realistic surface test): 1.91M cycles, 153ms a frame (worst 182ms).
  Slower than per-walk: each corner's setup only serves about 1.5 walks, and most setup
  cost is loads, stores and bookkeeping rather than MULS. Stepping plus surface tests are
  only about 8ms. All 655 walks end on just 68 distinct edge lines a frame (about 7 edges
  a line), so following each edge line once is the restructure that should pay.
- Whole pipeline measured (harness/kernels/pipe.s, bit-exact against a Python model):
  visibility (face fills + rays) 1.92M, walk edges 1.93M, line-following edges 3.47M,
  tile emission 1.06M cycles on the sub CPU (139ms if moved to the main CPU). Best
  total about 3.85M cycles (308ms, about 3fps) against 1.0M for 12.5fps. Costs are per
  face (about 13k cycles, 137 faces a frame) and per edge, not per tile, so a smaller
  view barely helps (28x16 saves 11-20%). Tiles cost about 1,230 cycles each, not 120.
  Conclusion: the grid-of-small-blocks tile renderer is about 4x too slow as designed.
- Portal world (20 convex boxes, 31 portals, walls split into quads of up to 4x4,
  decor and stripes dropped; harness/kernels/portal.s, bit-exact against the model):
  front end 1.08M (about 38 polygons, about 120 projections at about 930 cycles, clipping
  about 0.5M), polygons to tile corners and sides 1.09M, tiles 0.83M. Total 3.01M
  (241ms, about 4fps), or 2.17M with tiles on the main CPU. About 40% cheaper than the
  block grid, still about 3x over budget for 12.5fps.
- Bitmap back end (harness/bitmap, disc_tests/bitmap): flat-shaded 256x160 4bpp bitmap
  in 1M Word RAM, read by the main CPU through the cell image view as tiles. Fill of the
  portal polygons, painter's order, tuned: 571k cycles (45.7ms) average, 65ms worst;
  cost is per row and span, not per pixel. On a disc in Genesis Plus GX (PAL): transfer
  alone gives 25 images a second (a full image takes two vblank DMA periods; blanking
  the unused border lines raises a period from 17 to 27 tile columns), 21 with the fill
  running. NTSC is calculated at about 12 a second, 30 with border blanking. Facts from
  Genesis Plus GX source: Word RAM DMA drops the last source word and writes a stale first
  word (start 2 bytes in, write the first word by hand); register 0xA12006 holds the
  hblank vector's low word and must be set to 0xFD0C.
- Portal front end (1.08M) + bitmap fill (0.57M) = about 1.65M cycles, 132ms (about
  7.5fps), against 3.01M for portal + tiles. The front end is now the largest cost, and
  clipping is about half of it.
- Bitmap flight disc speed pass (emulator, PAL, autopilot lap): 6.5 -> 9.4 images/s
  average, median image 148 -> 105ms. Movement 18.3 -> 1.2ms; front end 83 -> 65ms (C plus
  assembly hot paths; exact portal-window clipping beat painter's order without clipping,
  90ms, and bounding-rectangle clipping, 119ms); fill unchanged at about 45ms (a row-span
  fill was slower, 60ms). The 25/s transfer cap binds once rendering is under 40ms; a
  216-pixel-wide image fits one DMA period with border blanking and would allow 50/s.
  Estimated ceiling for this approach: about 15fps. Fewer, larger wall quads is the main
  remaining lever (a content decision).
- Texture mapping with the CD graphics ASIC (disc_tests/flight_tex, fly_tex.bat): works.
  Each wall's texture sits in a stamp map with transparent surround and repeat off; walls
  are drawn front to back in underwrite mode, so portal windows need only a bounding
  rectangle. ASIC lines are affine, so a whole wall as one job bends the texture and opens
  holes; walls are drawn as 16-pixel vertical strips with exact values at strip edges.
  ASIC needs 2M Word RAM: the main CPU copies the image to work RAM and hands Word RAM
  back. Emulator speed: median 3.6 images/s (mean 288ms: movement 32, front end 88, trace
  building 154, ASIC wait 1). ASIC time about 35ms by Genesis Plus GX's model, which
  ignores contention with sub CPU Word RAM access (could be up to 2x on hardware).
  Built on the pre-speed-pass common code; estimated ceiling 8-12 images/s with assembly.
- Not yet counted: the real surface check per step (guess 40-80 cycles), rays, faces,
  tile writes.

## Speed ESTIMATES (superseded for edges by the measurements above)
Assumed cycles: 350 a ray, 70 a grid step, 350 an edge sum, 700 a face, 100 a culled
face, 40 per corner a face covers, 120 a tile. All guesses.
- Mega Drive at 7.67MHz: about 15fps, or 19 without the scroll border, before game logic.
- Whole renderer on the CD's 12.5MHz 68000: about 25fps.
- Main CPU building the tilemaps as well: about 32ms on the CD side, so 30fps is borderline.

## Tried or rejected
- Jumping rays by stored wall distance: steps fell from 7.3 to 3.9, but each jump needs
  multiplies, so probably slower on a 68000.
- Tweening depths between frames: rejected, walls would bend and snap back.
- Shadow mode for extra dark bands: 8 to 10 usable bands, but it covers whole tiles on
  both planes and leaves blocky patches. Better kept for lighting effects. It needs both
  planes low priority; a blank high-priority tile cancels it.
- For smoother bands, 12 shades would be about 970 tiles (30KB).

## Mega CD notes (from general knowledge; confirm in the hardware docs)
- The sub CPU cannot reach the VDP or main RAM. Results pass through 256KB word RAM.
- Two tilemaps are about 3.5KB a frame; vblank fits roughly 6KB, so allow two or three
  large scaled robots updating at once.
- Prescaled sprites cannot roll with the camera. The CD chip can rotate them.
- Load the level into program RAM up front so CD music can keep playing.

## Browser testing
EmulatorJS supports Mega CD with its genesis_plus_gx core and needs a BIOS for the disc's
region (emulatorjs.org/docs/systems/sega-cd). Untested for this project. Let the user pick
a BIOS file locally; do not bundle one.

## Map rules that help
Strict 3D grid, solid border, short sightlines, bigger blocks, long flat single-colour
walls, few lone blocks.
