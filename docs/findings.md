# What the Ascent spike taught us

Ascent set out to see whether a Descent-style 6DOF tunnel shooter could run on the Mega CD.
It can render one, but not fast enough for that kind of game. This page collects what we
measured, so it can feed the next Mega CD project. Details and raw numbers are in
`docs/design.md` and the READMEs under `harness/` and `disc_tests/`.

All speeds are measured, either on a cycle-exact 68000 core (Moira, in `harness/`) or on
real disc images in Genesis Plus GX (PAL, Sean's EU BIOS). None are from hardware yet.
Emulator timing is close but not proof.

## The discs (double-click in the repo root)
| Launcher | What it shows | Speed (emulator, PAL, autopilot lap) |
|---|---|---|
| `fly_tiles.bat` | Portal level drawn with 8x8 edge tiles (the original idea) | about 4 images/s |
| `fly_bitmap.bat` | Same level, flat-shaded bitmap | 9.4 images/s average |
| `fly_tex.bat` | Same level, texture-mapped by the CD graphics ASIC | 6.2 images/s median (6.4 mean, worst about 2.6) |

## Conclusions
1. **A Descent-speed game is out of reach.** Flat-shaded tops out around 15fps (estimate
   after the measured 9.4); textured measured 6.2 median after a full performance pass.
   Both are fine for a slower game.
2. **The tile renderer was a dead end.** Its cost is per face and per edge, not per tile:
   about 4x too slow even with a portal level. A smaller view barely helped.
3. **Bitmaps work on the Mega CD.** The sub CPU draws a 256x160 4bpp image into Word RAM,
   the main CPU reads it as tiles through the 1M cell image view and DMAs it. 20KB moves
   in two vblank DMA periods on PAL (25 images/s cap); a 216-pixel-wide image fits one
   period with border blanking (50/s). NTSC is much tighter unless the border is blanked.
4. **The graphics ASIC is a good texture mapper with one trick and one catch.**
   - Trick: put each texture in a stamp map with a transparent surround (repeat off) and
     draw front to back in underwrite mode. Walls come out the right shape and portals need
     only a bounding rectangle, so the costly exact portal clipping goes away.
   - Catch: ASIC lines are affine, so walls have to be drawn as narrow vertical strips
     (16 pixels) with exact texture values at strip edges, or textures bend and holes open.
     Building those trace tables is the sub CPU's biggest cost. Choosing strip width
     (16-256px) and exact-sample row spacing per wall was the biggest single win.
   - The sub CPU is the limit, not the ASIC: it waits on the ASIC about 12ms a frame.
   - Known artifact left in: black slivers where some walls join.
   - 32x32 stamps fit five procedural materials, with 4 distance shade bands each, in a
     16-colour palette of two 6-step ramps plus light colours.
5. **Big convex cells (portals) beat a grid of small blocks.** Work scales with visible
   faces, so levels should use large, simple rooms and corridors.

## 68000 costs worth remembering (sub CPU, 12.5MHz)
- DIVS/DIVU about 140-160 cycles; avoid them in inner loops. A crossing test that only
  needs a few bits of the result can compare and subtract instead (97 cycles, no errors).
- Setup, loads and stores dominate small loops more than the multiplies do.
- A full-screen 256x160 fill of plain long writes is only about 61k cycles; real fills cost
  per row and per span (about 45ms a frame for about 26 polygons).
- Camera position in 8.8 fixed point and ray directions in s1.14 made distances exact.

## Hardware facts we confirmed (from Genesis Plus GX source, verify on hardware)
- Word RAM DMA: the first word written is stale and the last source word is dropped. Start
  the source 2 bytes in and write the first word by hand.
- 0xA12006 holds the hblank vector's low word; set it to 0xFD0C before enabling hblank.
- A VDP register write between a VRAM address command and its data corrupts the write.
- Border blanking by counting hblank interrupts drifts if interrupts are masked; read the
  VDP line counter instead.
- An empty plane entry of 0 draws tile 0; point empty entries at a blank tile.
- The ASIC needs 2M Word RAM; the main CPU can copy the finished image to work RAM and hand
  Word RAM straight back. Genesis Plus GX doesn't model ASIC slowdown from sub CPU Word RAM
  access, so real ASIC time may be up to about 2x.

## Directions for the next project
- **Fast games:** small sprites scaled and rotated by the ASIC, over tile backgrounds.
- **Slower 3D:** this textured portal engine suits something that doesn't need speed, such
  as a dungeon crawler with up and down movement and metroidvania-style doors. Grid-based
  movement with turn animations would hide the frame rate; doors fit naturally as portals
  that open and close.

## Tooling to reuse
- WSL Ubuntu m68k GCC plus Megadev; `run.bat <disc>` builds and opens RetroArch.
- `harness/`: run 68000 kernels on Moira against data exported from a JS prototype, with
  per-region cycle profiles. This settled every speed question before anything was built on
  disc.
- `tools/emu/retro_run.py`: headless Genesis Plus GX with scripted pad presses and screenshots.
