# Texture spike: walls texture-mapped by the Mega CD graphics ASIC

The portal test level, flown like `fly_bitmap`, but every wall is texture-mapped, and the
texture mapping is done by the Mega CD's graphics chip (the "ASIC": stamp and trace
rendering into an image in Word RAM). It works: walls are perspective-correct apart from
small seams, including walls seen through portals. It runs at about 3.6 images/s in
the emulator, against 6.5 for the flat-shaded bitmap disc. The sub CPU's work is the limit.
The ASIC barely keeps the sub CPU waiting.

Run: `fly_tex.bat` in the repo root (same as `run.bat flight_tex`; add `nobuild` to skip the build).
Same pad and autopilot as the other flight discs.

## How it works

- **Sub CPU, preparation** (runs while the main CPU copies the previous image out):
  1. Moves the camera.
  2. Runs its own front end, in C (`tex.c`, not the harness's `portal.s`). The front end
     traverses portals with screen rectangles only: there is no polygon clipping to portal
     windows.
  3. Projects each visible wall. Walls are clipped only to the near plane and a 6x guard
     band, with outcode and tight-frustum rejection first.
  4. Makes a draw item for each wall: its outline, its job rectangle (the outline's bounds
     inside its box's window), and its projective texture constants.

     The constants come from this: a wall point is O + uA + vB, and a screen ray is
     d = (x', y', 152). Then u = (O×B · d)/(B×A · d) and v = (A×O · d)/(B×A · d). Camera-space
     coordinates of grid points come from per-frame tables, built with adds only, with no
     multiplies per vertex.
- **Sub CPU, rendering** (once Word RAM is back):
  1. Clears the 256x160 4bpp image to 0, and sets the ASIC's priority mode to underwrite
     (it writes only where the image is 0).
  2. Goes through the walls front to back, in breadth-first order through the portals.
     Each wall is cut into vertical strips 16 pixels wide, and each strip is trimmed to the
     rows the outline covers within its columns.
  3. Builds a trace table for each strip and starts an ASIC job for it. While the ASIC runs
     that job, the sub CPU builds the next strip's trace table.
  4. The texture sits in a stamp map surrounded by stamp 0, and repeat is off. So pixels
     inside a strip's rectangle but outside the wall read colour 0 and write nothing, and
     nearer walls, drawn first, mask farther ones. This also replaces clipping to portal
     windows.
- **Trace values:**
  - Each trace line is one straight walk through texture space, so within a strip the texture
    is affine across the line. At the strip's edges it is exact.
  - Down a strip edge (fixed screen x), an upright wall's texture coordinates are linear in y.
    So exact samples are needed only every 2^n lines, with n picked per wall from how fast
    its depth term changes down the screen (`ADAPT`): dense on floors and ceilings, sparse
    on upright walls. Everything between samples is linear, using adds only (`emit_lines`, in
    assembly).
- **Main CPU** (`src/ip.s`):
  1. When the sub CPU returns 2M Word RAM, it copies the 20480-byte image (already in VDP
     tile order) and its stats into work RAM with movem.
  2. It gives Word RAM straight back.
  3. It DMAs the copy from work RAM into the VRAM buffer that isn't on screen, one 640-byte
     column at a time while the display is blanked. Border blanking is kept from
     `flight_bitmap`. DMA from work RAM has no Word RAM quirk.
  4. It flips plane A to that buffer.
- **Textures** are built by the sub CPU at boot, as placeholders: panels, bricks and grating,
  one for each wall colour, each in 4 shades (two tones from the bitmap disc's 3x5 palette).
  - Each texture tile is 64x64 texels per grid unit, made of 4x4 stamps of 16x16 pixels.
  - There is one stamp map for each texture, shade and wall size (1-4 by 1-4 units):
    192 maps of 512 bytes.
  - Colour 0 is never used inside a texture, because 0 means transparent.

## Facts relied on, with sources

All from Genesis Plus GX (`~/src/Genesis-Plus-GX/core/cd_hw/gfx.c` and `scd.c`, commit 51348f6)
and Megadev (`lib/sub/gate_arr.def.h`, `examples/transforms/src/spx.c`). Sega's manuals
weren't consulted.

- **The ASIC works only in 2M mode, with Word RAM assigned to the sub CPU.**
  - It reads stamps, maps and traces, and writes the image, all in 2M Word RAM.
  - `gfx_update` halts the operation unless MODE=0 and RET=0.
  - When the sub CPU sets RET, any running operation is synced first.
  - While the main CPU owns Word RAM, the sub CPU locks up if it touches Word RAM
    (`s68k_lockup_*` in scd.c). It never does in this disc.
- **Registers** (sub CPU addresses; Word RAM offsets are written divided by 4):

  | Register | Meaning |
  |---|---|
  | 0xFF8058 | Bit 0 repeat, bit 1 32x32 stamps, bit 2 4096x4096 map; bit 15 reads 1 while a job runs. We use 0: 16x16 stamps, 256x256 map, no repeat. |
  | 0xFF805A | Stamp map base. For 16x16 stamps on a 256x256 map it is a multiple of 0x200 (mask 0x3FE00). |
  | 0xFF805C | Image height in cells, minus 1 (we use 19). |
  | 0xFF805E | Image start address. It points at a cell (32-byte aligned); the image is column-major, so `next column = (cells+1)*64 - 7` dots. |
  | 0xFF8060 | Bits 0-2: pixel offset inside the cell; bits 3-5: line offset inside the cell. |
  | 0xFF8062 | Width in pixels (9 bits). |
  | 0xFF8064 | Lines (8 bits). |
  | 0xFF8066 | Trace table address (multiple of 8 bytes). Writing it starts the job. |
- **Trace table:** 4 words a line:
  - X start and Y start, in 13.3 fixed point;
  - X step and Y step per pixel, in 5.11 fixed point.

  The position runs in 24 bits. With repeat off, any position outside the map produces
  colour 0, and stamp 0 always produces colour 0.
- **Priority mode** is bits 3-4 of 0xFF8003: 01 is underwrite, applied per pixel nibble. Writing
  0x08 with RET=0 leaves Word RAM ownership alone. Returning Word RAM writes 0x09, which
  keeps underwrite on.
- **Stamp pixel layout:** a 16x16 stamp is 4 cells in column-major order
  (top-left, bottom-left, top-right, bottom-right). Each cell is a VDP tile with the high
  nibble as the left pixel.
- **Timing, as Genesis Plus GX models it:** each line of a job costs
  `3 * (4 + 2*W + (W+3)/4)` sub CPU cycles: 4 reads for the trace, 2 reads per pixel, and one
  read-modify-write per 4 pixels, at 3 cycles each.
  - That's about 1,740 cycles for a 256-pixel line, or about 22ms for a full 256x160 screen.
  - The sub CPU keeps running meanwhile, so the ASIC runs in parallel with it.
  - **Where hardware may differ:** the emulator's own comment says that on hardware each access
    can be delayed by 1-3 cycles by refresh or by sub CPU accesses to the same Word RAM bank,
    and that this isn't emulated. This disc writes trace tables into Word RAM while jobs run,
    so real ASIC time could be up to about 2x the model. Even then it should stay hidden
    behind the sub CPU's own work at today's speed, but that's unmeasured.

## Results (Genesis Plus GX, PAL, autopilot lap, frames 1500-4500)

These are emulator timings, not hardware. The sub CPU's time comes from its stopwatch;
`sample_tex.py` reads it from work RAM. Cycle splits come from the harness's Moira core
(`bench.sh`).

| Version | Images/s, median (mean) | Sub CPU loop ms: mean / median / 90% / max | Look |
|---|---|---|---|
| **Default: 16px strips, per-wall rows (ADAPT=6), strips trimmed** | **3.6 (3.8)** | 288 / 274 / 402 / 565 | close to the reference |
| 32px strips, per-wall rows, not trimmed | 4.5 (4.6) | 233 / 220 / 319 / 493 | small holes along edges |
| Earlier method: one job per wall, exact at the outline's edges every 16 lines (affine across the whole wall) | 5.6 (5.5) | 190 / 185 / 233 / 306 | bad: textures bend, black holes |
| Reference: 16px strips, exact every 4 lines | about 2 | about 470-800 in the fixed views | |
| (flat-shaded `fly_bitmap`, for comparison) | 6.5 | 156 mean | |

**Default, per image (means):**
- Movement and collision: 32ms. That's the shared movement code; see the notes.
- Front end: 88ms.
- Trace building: 154ms, about 510 exact sample points and about 3,600 trace lines over about
  81 ASIC jobs.
- Waiting for the ASIC: 1ms.
- Clear: 4ms.
- Waiting for the main CPU's copy: 0ms. The copy (about 13ms by instruction count) is always
  finished before the sub CPU needs Word RAM back.

**Moira split of front end plus traces, default:**
- Trace building, about 160ms:
  - `strip_trace` 38ms (segment set-up and steps)
  - `ratio2` 38ms (about 860 cycles per exact point: 2 divides)
  - `emit_lines` 35ms (about 130 cycles a line)
  - `item_samples` 27ms
  - `strip_rows` 23ms
- Front end, about 88ms:
  - `cam_vert` 22ms (outcodes and projection)
  - `outline` 20ms
  - `make_item` 12ms
  - `clip_plane` 10ms

**ASIC time, as the emulator models it:** about 3,600 lines of about 16 pixels comes to about
440k cycles, roughly 35ms a frame. That runs alongside trace building, so it costs only the
1ms of waiting.

**Sampling trade-off.** All in `private/shots/`:
- `tex_compare_strips.png`, rows are three fixed views and columns are:
  1. the reference
  2. one strip
  3. 64px strips
  4. 64px strips, looser
  5. 32px strips
- `tex_compare_narrow.png`, columns are:
  1. the reference
  2. 16px strips at ADAPT 6
  3. 16px strips at ADAPT 5
  4. 32px strips at ADAPT 6
- `tex_compare_final.png`: the reference beside the default.

Wide strips fail in shape, not just texture: the affine error moves where the texture edge
lands, so pixels inside a wall read as transparent (black holes) or a wall spills past its
edge. 16px strips are the narrowest that look clean. Looser row spacing (ADAPT 5) shows seams.
Autopilot screenshots: `tex_autopilot_1..4.png` and `tex_autopilot.png`.

## What it would take to go faster (estimates, not built)

- **The sub CPU's work is about 250ms of C.** By instruction counts, an assembly version of
  the sample-point and strip loops, sharing points between neighbouring strips rather than
  recomputing set-up, could reach about 2-3x faster trace building. Reusing the harness's
  assembly ideas for the front end could cut its 88ms by about a third.
- **The floor is then the ASIC** (about 35ms modelled, maybe up to 2x on hardware) and the
  20KB copy-and-DMA path, which caps at 25 images/s. So roughly 8-12 images/s looks like the
  ceiling for this design. That's a guess.
- **Fewer exact points:** points per frame are rows x strip edges. Floors and ceilings need
  dense rows; upright walls need almost none. Lower resolution (for example 128-pixel-wide
  strips drawn at double width) isn't available. The ASIC can't scale its output, and a
  half-width image would need the main CPU to double pixels.

## Notes and caveats

- **Timing:** these are emulator numbers. The ASIC's word RAM contention isn't emulated.
- **Movement and collision cost 30ms** here, more than Moira predicts (`step` at about
  0.7ms a vblank on Moira, about 2.3ms on the disc). I didn't chase it; it's the shared
  movement code, which `flight_bitmap` also spends about 20ms on.
- **Portal order is breadth-first**, which is right for this level's views. With loops in the
  portal graph, a farther box can be visited before a nearer one; that would show as a
  wrong wall in a few pixels. Not seen in testing.
- **Walls straddling the near plane** keep the texture running past the clip edge (it is
  extrapolated). That is approximately right, since the wall really continues there.
- **`FREEZE=vblanks`** flies the autopilot that many vblanks at boot, then holds the view. It
  was used for the comparisons, and it takes longer to boot.
- **Front end:** this disc doesn't use the harness's verified `portal.s`. Its C front end
  isn't checked bit-for-bit against a model; it was checked only by eye, against the
  reference renders.

## Files

| File | What it is |
|---|---|
| `tex.c` | Sub CPU program: movement, front end, trace building, ASIC jobs, boot-time textures, `bench()` for the harness |
| `crt.s` | Start-up, stopwatch, `clear_image`, `emit_lines` |
| `data.s`, `gen_tex.py` | Level, path and palette data, written to `out/` |
| `sp.inc`, `spx.ld` | SP wrapper and link script (copied from `disc_tests/common`) |
| `pad.inc` | Main CPU vblank pad handler and readouts |
| `src/ip.s`, `src/sp.s`, `makefile` | The Megadev disc |
| `build_tex.sh [SAMPLE_N=0\|4..64] [ADAPT=6] [STRIP_SH=4] [FREEZE=n]` | Builds `build/flight_tex.iso` and `.cue` |
| `sample_tex.py [iso] [start end step]` | Timings over an autopilot run (headless) |
| `bench.sh [...]` | Moira profile of the front end and traces, by function (needs `~/ascent-harness/bin/m68kcall`) |

**Screen readouts:**
- Top row:
  - F = images per second;
  - S = sub CPU ms per image (the whole loop);
  - E = front end;
  - D = movement.
- Bottom row:
  - V = 50/60;
  - M = image number;
  - A = autopilot;
  - B = ms spent waiting for the ASIC;
  - C = ms building trace tables.
