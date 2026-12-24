# Bitmap transfer test disc

This measures back end B's transfer on a real disc image in Genesis Plus GX. The sub CPU runs the
harness's filler (`harness/bitmap/kernels/fill.s`, tuned) on the portal stand-in's polygon
lists, in its 1M Word RAM bank. It times each frame with the stopwatch, then swaps banks.
The main CPU DMAs each image from the cell image view, one 20-tile column at a time, into the
VRAM buffer that's off screen, then flips. See `harness/bitmap/README.md` for the hardware facts.

## Build and run (WSL)

    bash disc_tests/bitmap/build.sh [BORDER=1] [NORENDER=1]    # -> build/bmtest[_border][_norender].iso
    bash disc_tests/bitmap/shoot.sh 1800 bmtest_border         # -> private/shots/bmtest_border_{a,b,c}.png

- `BORDER=1` blanks the display outside the image (lines 0-31 and 192-223) using hblank
  interrupts, so those lines become DMA time too.
- `NORENDER=1` skips the fill, to measure the transfer alone.

## Screen readout

| Field | Meaning |
|---|---|
| F | images shown in the last second |
| C | most columns moved in one DMA period in the last second |
| S | sub CPU fill time in stopwatch ticks (30.72 µs each) |
| M | image number |
| A | polygon list (frame) index |

## Results (Genesis Plus GX, PAL, EU BIOS; emulator timing, not hardware)

| Build | F (images/s) | C (columns a period) |
|---|---|---|
| normal | 21 | 17 |
| normal, no render | 25 | 17 |
| border blanking | 21 | 27 |
| border blanking, no render | 25 | 27 |

- **The images arrive intact.** The quirk workaround and the column-major tile map are right.
- **Transfer needs 2 periods per image either way** (32 columns), so it caps at 25 images a
  second on PAL. With rendering on, the sub CPU's fill is the limit.
- **Sub CPU timing agrees with Moira**: the stopwatch reads about 2% above Moira for the same
  frames, for example frame 0 at 999 ticks against 978. That's two emulators agreeing, not hardware.
- **NTSC, calculated rather than run**, at about 5.3 lines a column:
  - normal: 38 blank lines give about 7 columns a vblank, so 5 vblanks an image (12 a second);
  - border blanking: about 95 lines give about 17 columns, so 2 periods (30 a second).
