# Texture spike: walls texture-mapped by the Mega CD graphics ASIC

The portal test level, flown like `fly_bitmap`, but every wall, floor and ceiling is
texture-mapped, and the texture mapping is done by the Mega CD's graphics chip (the "ASIC":
stamp and trace rendering into an image in Word RAM). Five procedural materials, including
lit ceiling panels whose lights don't darken with distance. It runs at **6.2 images/s median**
on an autopilot lap in the emulator, against 3.6 for the first version of this spike and 9.4 for
the flat-shaded bitmap disc after its speed pass. The sub CPU's work is the limit. The ASIC
only keeps it waiting about 10ms a frame.

Run: `fly_tex.bat` in the repo root (same as `run.bat flight_tex`; add `nobuild` to skip the build).
It starts on autopilot; same pad as the other flight discs.

## What we learned

- **What limits speed is the sub CPU, not the ASIC.** Final split per image (lap means):

  | Stage | ms |
  |---|---|
  | Front end: visibility, with about 140 faces tested and about 20 drawn | 62 |
  | Trace building | 91 |
  | Waiting for the ASIC | 12 |
  | Clearing the image | 4 |
  | Movement | 2 |

  Trace building is the price of perspective:
  - The ASIC walks one straight line through texture space per output line.
  - So perspective-correct walls must be cut into vertical strips, with exact texture
    coordinates (one divide each, about 700 cycles) at every strip edge on sampled rows,
    and 8 bytes of trace table written for every line of every strip (about 130 cycles a
    line, about 2,000 lines a frame).
  - Wide strips are cheaper but the shapes break: the texture edge lands in the wrong place,
    so walls get holes or spill over their edges.
  - Making the strip width and row spacing per wall (wide for walls seen square-on, narrow
    for oblique walls, floors and ceilings) was the biggest single win.
- **What the ASIC is good for.** It maps a texture over any area with one affine walk per line,
  in parallel with the sub CPU, and two features come free:
  - **transparency:** stamp 0 and anything outside the map read as colour 0, so the
    texture's own edges cut out the shape;
  - **priority modes:** underwrite writes only into empty pixels, so drawing front to back
    gives occlusion without a depth buffer or portal-window clipping.

  Its cost model (as Genesis Plus GX implements it) is about 6.8 sub CPU cycles a pixel plus
  12 a line, which is cheap. What's expensive is anything that needs many short jobs or many
  trace lines, and perspective does. Its natural use is a few large rotated and scaled things
  per frame: sprites, a road or a floor plane, a rotating backdrop. Each is one job with
  smooth trace values, and costs almost nothing on the sub CPU.
- **What this means for games:**
  - Full-screen perspective-textured 3D at 6-7 images/s suits something slower, such as a
    dungeon crawler (with up and down, or doors), but not a fast 6DOF shooter.
  - The display path caps at 25 images/s anyway: the ASIC needs 2M Word RAM, so the main
    CPU copies 20KB a frame to work RAM and DMAs it over two blanking periods.
- **Emulator-only uncertainty:**
  - Genesis Plus GX doesn't model the ASIC being slowed by memory refresh or by the sub CPU
    using Word RAM at the same time; its own source says so. This disc writes trace tables
    while jobs run, so real ASIC time could be up to about 2x the model. Waiting for the ASIC
    would then grow from about 10ms to perhaps 30-40ms.
  - The main CPU's Word RAM wait states are unknown.
  - Sub CPU timing in the emulator matched the Moira 68000 core within a few percent on
    every kernel compared.
  - Nothing here has run on hardware.

## How it works

- **Sub CPU, preparation** (runs while the main CPU copies the previous image out):
  1. **Movement:** worked out once per image (the speed pass's method from `disc_tests/common`).
  2. **Front end** (`tex.c`, plus `vtx.s` for vertices and outcodes): portal traversal with
     screen rectangles only, with no clipping to portal windows. A box reached again through
     a portal whose rectangle extends beyond the window it was drawn with is drawn again with
     the union. Underwrite keeps what's already there, and this fixed black wedges where
     part of a box was missing.
  3. **Walls:** each is rejected by outcodes against the near plane, the guard band and the
     tight view frustum, then clipped only to the near plane and a 6x guard band.
  4. **Draw items:** one for each wall: its outline, its job rectangle, its projective
     texture constants (u = (O×B · d)/(B×A · d), v = (A×O · d)/(B×A · d), with d the
     pixel's ray), its material, shade band and stamp map, and its strip width and row
     spacing.

     The spacing is chosen from how much the depth term B×A · d changes across and down the
     wall. Strips run from 16 to 256 pixels wide, and rows from 4 to 64 lines between exact
     samples.
- **Sub CPU, rendering** (once Word RAM is back):
  1. Clears the image and sets the ASIC to underwrite.
  2. Goes through the walls front to back.
  3. Exact texture coordinates are computed at the strip edges on the sample rows
     (`row_points` in `pts.s`: adds along the row, one reciprocal per point, then
     `row_steps` for each strip's per-pixel step).
  4. Each strip is trimmed to the outline's rows, then its trace table is written
     (`strip_trace`, with `emit_lines` in `crt.s` doing the linear rows), and its ASIC job
     is started.
  5. The sub CPU builds the next strip while the ASIC draws the last one.
  6. Returns Word RAM to the main CPU.
- **Main CPU** (`src/ip.s`):
  1. Copies the 20KB image (already in VDP tile order) and its stats to work RAM.
  2. Hands Word RAM back.
  3. DMAs the copy into the VRAM buffer that isn't on screen, while the display is blanked
     (border blanking as in `flight_bitmap`).
  4. Flips to that buffer.
- **Look** (all generated at boot by the sub CPU; placeholders for Sean's art):
  - **Palette:** 0 is void, 1-6 are a cool steel ramp, 7-12 a warm rust ramp, 13 light glow,
    14 light, 15 indicator red.
  - **Materials:** 64x64 texels per grid unit, as 2x2 stamps of 32x32:
    - bevelled steel panels with rivets and vents;
    - riveted, weathered rust plates;
    - steel pipes with brackets and red valves;
    - floor grating in a frame;
    - ceiling panels with light strips.
  - **Tones:** each material has 3 tones (dark, main, highlight) taken from its ramp at the
    shade band, in 4 bands. The light, glow and red don't darken, so the lights read as lit.
  - **Shading:** the band comes from the depth of the wall's centre, minus one for x-facing
    walls and ceilings (directional shading).
  - **Which material where:** floors get grating, ceilings get the lights, rust-coloured walls
    get plates, and steel walls get panels or pipes depending on position.

## Facts relied on, with sources

All from Genesis Plus GX (`~/src/Genesis-Plus-GX/core/cd_hw/gfx.c` and `scd.c`, commit 51348f6)
and Megadev (`lib/sub/gate_arr.def.h`, `examples/transforms/src/spx.c`). Sega's manuals
weren't consulted.

- **The ASIC works only in 2M mode, with Word RAM assigned to the sub CPU** (`gfx_update`
  halts unless MODE=0 and RET=0). The sub CPU locks up if it touches Word RAM while the main
  CPU owns it (`s68k_lockup_*`).
- **Registers** (sub CPU addresses; Word RAM offsets are written divided by 4):

  | Register | Meaning |
  |---|---|
  | 0xFF8058 | Bit 0 repeat, bit 1 32x32 stamps, bit 2 4096x4096 map; bit 15 reads 1 while a job runs. We use 2: 32x32 stamps, 256x256 map, no repeat. |
  | 0xFF805A | Stamp map base: a multiple of 0x80 for 32x32 stamps on a 256x256 map (8x8 entries, 128 bytes). |
  | 0xFF805C | Image height in cells, minus 1 (19). |
  | 0xFF805E | Image start address: points at a cell; the image is column-major. |
  | 0xFF8060 | Bits 0-2: pixel offset inside the cell; bits 3-5: line offset inside the cell. |
  | 0xFF8062 | Width in pixels. |
  | 0xFF8064 | Lines. |
  | 0xFF8066 | Trace table address. Writing it starts the job. |
- **Trace table:** per line, X and Y start (13.3 fixed point) and X and Y step per pixel
  (5.11). Positions outside the map, or on stamp 0, give colour 0.
- **32x32 stamps:** the stamp number's low 2 bits are masked, so stamp k sits at k×512 and
  the map entry is 4k. A stamp is 4x4 cells in column-major order, each cell a VDP tile.
- **Priority mode** is bits 3-4 of 0xFF8003 (01 is underwrite, applied per pixel nibble).
  Writing 0x08 with RET=0 leaves ownership alone; returning Word RAM writes 0x09.
- **Timing model:** each job line costs `3 * (4 + 2*W + (W+3)/4)` sub CPU cycles, and the
  sub CPU keeps running meanwhile. Contention and refresh delays aren't emulated.

## Results: each step on the same autopilot lap (Genesis Plus GX, PAL, frames 1500-4500)

These are emulator timings. A faster disc sees different moments of the lap, so how heavy the
sampled views are varies from step to step: steps 5 and 6 happened to sample heavier views,
with about 300 exact samples a frame against about 200. The fixed-camera profile at the end
is the steadier comparison.

| Step | Images/s: median / mean / worst 10% / worst | Loop ms: mean / median / 90% / max | ms: movement / front end / traces / ASIC wait |
|---|---|---|---|
| 0. As first committed (0ad1376) | 3.6 / 3.8 / 2.5 / 1.8 | 288 / 274 / 402 / 565 | 32 / 89 / 154 / 1 |
| 1. Movement once per image | 5.0 / 4.8 / 3.6 / 2.8 | 216 / 209 / 278 / 359 | 1.9 / 88 / 114 / 1 |
| 2. Sample points in asm (adds and one reciprocal each); strip rows per wall in one pass | 5.0 / 5.3 / 4.2 / 3.3 | 198 / 195 / 251 / 289 | 1.7 / 87 / 96 / 2 |
| 3. Strip width per wall (16-256 px); tight frustum rejection for walls behind the near plane too | 7.1 / 7.1 / 5.0 / 3.3 | 151 / 143 / 197 / 294 | 1.5 / 69 / 63 / 8.5 |
| 4. Redraw a box whose window grows (fixes missing wedges; costs a little) | 6.2 / 6.6 / 4.5 / 2.5 | 166 / 152 / 229 / 394 | 1.5 / 72 / 73 / 10 |
| 5. Vertex transform and outcodes in asm (`vtx.s`); strip steps in asm; row constants hoisted | 6.2 / 6.4 / 3.6 / 2.2 | 178 / 158 / 286 / 456 | 1.7 / 63 / 92 / 12 |
| 6. **Final:** new palette, 32x32 stamps, five materials | **6.2 / 6.4 / 3.6 / 2.6** | **177 / 158 / 280 / 386** | **1.6 / 62 / 91 / 12** |

**Fixed-camera profile** (`bench.sh`, harness Moira core, 10 autopilot cameras, front end
plus traces only):

| After step | ms per frame |
|---|---|
| 2 | 229 |
| 5, vertex asm | 219 |
| 5, row steps | 215 |

Final split:
- Trace building:
  - `pt_loop` 39ms
  - `emit_lines` 31ms
  - `strip_trace` 27ms
  - `item_samples` 22ms
  - `strip_rows_all` 11ms
  - `row_steps` 9ms
- Front end:
  - `outline` 19ms
  - `cam_vert_a` 16ms
  - `make_item` 13ms

Overlap: trace building already runs while the ASIC draws the previous strip. The sub CPU
waits on the ASIC about 12ms a frame, mostly for the big jobs that wide strips produce. It
never waits for the main CPU's copy.

**What's left, as estimates:**
- **Front end:** porting `outline` and `make_item` to asm, perhaps 15-20ms.
- **Traces:**
  - `strip_trace` set-up in asm, perhaps 15ms;
  - fewer exact points by sharing them between walls that meet;
  - fixed-point emit without the swaps, about 30% of the 31ms.

That might reach about 8-9 images/s on this level.

## Pictures

All in `private/shots/` unless noted:
- `tex_final_1.png` to `tex_final_6.png`, and `tex_final_strip.png`: six views of the final
  version, around the lap.
- `private/compare/tex_flythrough.mp4`: 40 seconds of the autopilot lap at real speed,
  3x nearest-neighbour.
- From the first pass (16x16 stamps, old textures), the sampling trade-off:
  - `tex_compare_strips.png`
  - `tex_compare_narrow.png`
  - `tex_compare_final.png`
- `tex_compare_adapt.png`: a reference beside fixed 16px strips and per-wall strips, for the
  current movement's views.

## Notes and caveats

- **Known artifacts:**
  - thin black slivers at some wall joins and silhouettes (rounding at texture edges);
  - in a few views, a black band where breadth-first portal order or a window rectangle
    misses part of a box.

  Both show as colour 0, since nothing is drawn there.
- **Near-plane walls:** walls straddling the near plane keep the texture running past the
  clip edge (it's extrapolated). That's approximately right, since the wall really continues.
- **Front end:** this disc's C and asm front end is checked by eye against reference renders,
  not bit-for-bit against a model.
- **Build options:**
  - `FREEZE=vblanks` holds a fixed view (for comparisons);
  - `SAMPLE_N`, `ADAPT`, `STRIP_SH` and `STRIP_MAX_SH` set the sampling;
  - `NOTIGHT` and `NOTRIM` switch off two optimisations, for checking.

## Files

| File | What it is |
|---|---|
| `tex.c` | Sub CPU program: movement, front end, sampling, strips, ASIC jobs, textures, `bench()` |
| `pts.s` | `row_points` (exact points along a row) and `row_steps` (per-strip steps) |
| `vtx.s` | `cam_vert_a` (vertex camera coordinates and outcodes) |
| `crt.s` | Start-up, stopwatch, `clear_image`, `emit_lines` |
| `data.s`, `gen_tex.py` | Level, path and palette, written to `out/` |
| `sp.inc`, `spx.ld`, `pad.inc` | SP wrapper, link script, main CPU vblank pad and readouts |
| `src/ip.s`, `src/sp.s`, `makefile` | The Megadev disc |
| `build_tex.sh [options]` | Builds `build/flight_tex.iso` and `.cue` |
| `sample_tex.py [iso] [start end step]` | Lap timings (headless) |
| `bench.sh [options]` | Moira profile of front end and traces |

**Screen readouts:**
- Top row:
  - F = images per second;
  - S = sub CPU ms per image;
  - E = front end;
  - D = movement.
- Bottom row:
  - V = 50/60;
  - M = image number;
  - A = autopilot;
  - B = ms spent waiting for the ASIC;
  - C = ms building traces.
