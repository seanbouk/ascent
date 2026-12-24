# Back end B: flat-shaded bitmap

The sub CPU fills convex screen-space polygons into a 256x160 4bpp bitmap in its 1M Word
RAM bank. The main CPU DMAs the bitmap to VRAM through the cell image view, so the main CPU
does no tile work at all. This folder measures the fill. `disc_tests/bitmap/` measures the
transfer on a disc in the emulator.

## Run

    python harness/tools/export_full.py           # Windows, once: harness/build/full.json
    bash harness/bitmap/run.sh                    # WSL: build, check against the model, profile, pictures

You need `m68kcall` from `harness/build.sh`, which `run.sh` builds if it's missing.
`--wait START:END:N` adds wait states, and `--polys FILE` picks the portal front end's per-frame export
(the default is `harness/data/portal_frames.json` when it exists).

## Pieces

- `kernels/fill.s`: the 68000 filler. Flags: `COVER=1` gives front-to-back drawing with a
  coverage bitmask; `TUNED=1` is the painter's filler with pre-biased accumulators, no clamps
  (clipping makes them unnecessary) and the span code inlined. Addresses can be overridden;
  the code is position independent.
- `tools/bm_model.py`: a bit-exact Python model of the filler and two stand-in front ends.
  - **proto**: the prototype's face list. Back-face culled, frustum clipped, sorted by
    face-centre distance, with no occlusion: a worst case.
  - **portal**: walks `harness/data/portal_level.json` box to box, clipping each wall to its
    portal window, so polygons never overlap.
- `tools/bm_check.py`: runs every frame on Moira, checks the bitmap byte for byte against
  the model, and profiles by stage.

Polygon format: word count, then per polygon a byte colour, a byte n and n × (x, y) words in
12.4 fixed point, clockwise on screen. Edges use one DIVS for an 8.8 slope. If that
overflows (steeper than 128 px a row, which only happens on edges covering 2 rows or fewer),
a direct MULS/DIVS fallback is used.

## Hardware facts used (sources)

- **Cell image layout** (Genesis Plus GX `core/cd_hw/gfx.c`, `gfx_init`): in 1M mode the
  main CPU reads 0x220000-0x22FFFF as VDP tiles, 32 tiles to a column, column-major. The
  same bytes are a plain linear 4bpp bitmap in the bank: 512 pixels wide, 256 bytes a row,
  high nibble = left pixel. The bank is at 0x0C0000 on the sub CPU and 0x200000 on the main.
  So the sub CPU draws a normal linear bitmap.
- **Word RAM DMA quirk** (`core/vdp_ctrl.c`, around line 920, noted as verified on hardware):
  the first word the VDP writes is stale bus data, and the last source word is dropped.
  Workaround: start the source one word in, and write the first word by hand.
- **1M bank swap** (`core/cd_hw/scd.c` around line 1201, `core/mem68k.c` around line 828):
  the sub CPU writes MODE=1 plus RET to its memory-mode register. RET=0 gives bank 0 to the
  main CPU and bank 1 to the sub CPU. The write clears DMNA when the swap completes.
- **Level 4 (hblank) vector** (`core/mem68k.c` line 552): its low word comes from gate array
  register 0xA12006, which Genesis Plus GX resets to 0xFFFF. Write 0xFD0C there before
  enabling hblank interrupts, or they jump to 0xFFFFFFFF.
- **Register writes and VRAM addresses** (`core/vdp_ctrl.c` around line 828): a VDP register
  write rewrites the address and code registers. An interrupt that writes a register between
  a VRAM address command and its data write corrupts the write.

These come from a hardware-tested emulator's source, not Sega's manuals.

## Results (Moira, zero wait states assumed, 12.5MHz, 19 frames)

Every variant matches the model byte for byte on all 19 frames.

| Input | Variant | Polygons | Spans | Overdraw | Avg cycles | ms | Worst ms |
|---|---|---|---|---|---|---|---|
| proto faces | painter | 107 | 2443 | 1.036x | 1,657,872 | 132.6 | 173.9 |
| proto faces | coverage, front to back | 107 | 2443 | (writes 40,855 px) | 2,574,436 | 206.0 | 255.9 |
| proto faces | painter, tuned | 107 | 2443 | 1.036x | 1,396,854 | 111.7 | 147.2 |
| portal walk | painter | 26 | 1111 | 1.000x | 690,350 | 55.2 | 78.4 |
| portal walk | painter, tuned | 26 | 1111 | 1.000x | 570,726 | 45.7 | 65.1 |
| portal front end's export (`harness/data/portal_frames.json`) | painter | 26 | 1112 | 1.000x | 690,915 | 55.3 | 78.3 |
| portal front end's export | painter, tuned | 26 | 1112 | 1.000x | 571,243 | 45.7 | 65.1 |

Where the tuned portal time goes: rows 71%, edge setup 14% (about 780 cycles an edge),
spans 12%, polygon setup 3%.

- **Overdraw is small**, even with no occlusion, so coverage testing costs more than it saves.
- **The cost is per row and per span, not per pixel.** A full screen is 5,120 long writes
  (about 61k cycles, 5ms), but the tuned portal fill is 571k.
- **The portal stand-in covers exactly 40,960 pixels in every frame**, so its walk is sound.
  The front end's own export (clipped to the view by `bm_model.export_frames`) gives the same
  cost and covers 40,957 pixels on average: rounding seams of about 3 pixels a frame.

## Not measured (guesses)

- **Portal front end** (traversal, projection, clipping to portal windows): about 150-300k
  cycles (12-24ms) a frame, for about 5.4 boxes, about 80 quads tested and about 26 drawn.
  The harness agent's front end will replace this guess.
- **A scanline fill**: since portal polygons tile the screen, render row by row from span
  lists and merge the nibbles at boundaries in registers. Estimate 10-17ms instead of 46ms.
- **Colour**: one 16-colour palette leaves 3 wall colours × 5 shades. The prototype's 8
  shades collapse in places; see the pictures.
