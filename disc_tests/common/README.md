# Flight spikes: both back ends on a real disc

Two flyable Mega CD discs on the portal test level (`harness/data/portal_level.json`), the
same front end (`harness/kernels/portal.s` `fe_frame`, relocated for the sub CPU), and
different back ends:

- **A, `flight_bitmap`**: front end, then the flat-shaded filler (`harness/bitmap/kernels/fill.s`,
  tuned, painter's order) into the sub CPU's 1M Word RAM bank. The main CPU DMAs it from the
  cell image view with border blanking (display path from `disc_tests/bitmap`).
- **B, `flight_tiles`**: front end, then `be_frame` and `t2_frame` (8x8 edge tiles). The sub CPU
  leaves the visible 32x20 of the plane A and B nametables in its bank; the main CPU copies them
  to the plane tables that are off screen and flips. The tile set (76 shapes x 8 colours +
  8 solids = 616 tiles, 19,712 bytes) is built by the sub CPU at boot from 608 bytes of masks
  and passed through 2M Word RAM.

Run: `fly_bitmap.bat` or `fly_tiles.bat` in the repo root (same as `run.bat flight_bitmap` / `run.bat flight_tiles`) (add `nobuild` to skip the build).
Pad: d-pad turns, B thrust, C reverse, A + left/right roll, A + up/down slide, Start toggles
the autopilot (on at boot; it follows the prototype's autopilot waypoints).

## Layout
- `common/`: `gen_flight.py` (level, tables, palettes, waypoints from the harness),
  `flight.c` (the sub CPU loop: input, camera, collision, kernels, bank swap), `crt.s`
  (start-up, 32-bit stopwatch, kernel wrappers), `data.s`, `spx.ld`, `sp.inc` (the SP, which
  embeds the program and copies it to 0x20000), `pad.inc` (main CPU vblank: pad and readouts),
  `build_flight.sh`, `shoot_flight.sh`, `check_flight.py`, `sample_flight.py`.
- `flight_bitmap/`, `flight_tiles/`: each disc's makefile and main CPU program (`src/ip.s`).
- Sub CPU memory: BIOS 0-0x5FFF, SP 0x6000, kernel work areas 0x10000-0x1EFFF, INT2 hook
  pointer 0x1FFF0, program 0x20000, filler input 0x30000, stack below 0x80000.

## Screen readouts
Top: F images shown per second, S sub CPU ms per image (everything), E front end ms,
C vblanks per sub CPU loop. Bottom: V 50/60, M image number, A autopilot, B camera box,
D movement and collision ms.

## Checks (WSL)
    bash disc_tests/common/build_flight.sh bitmap|tiles
    python3 disc_tests/common/sample_flight.py bitmap|tiles [start end step]   # timings over a lap
    python3 disc_tests/common/check_flight.py bitmap|tiles shot.png ramN-1,ramN [out.png]
`check_flight.py` compares a screenshot with the Python models at the camera the disc reports
(the main CPU copies the on-screen image's camera to work RAM 0xFFF040; dump it with
`disc_tests/bitmap/tools/retro_run_ram.py --ram`).

## Results (Genesis Plus GX, PAL, EU BIOS; emulator timing, not hardware)
Autopilot lap, frames 1300-4300, per image:

| Disc | Images/s | Sub CPU ms mean / median / 90% / max | Front end ms mean | Movement ms mean |
|---|---|---|---|---|
| bitmap | 6.5 | 156 / 148 / 226 / 295 | 83 | 18 |
| tiles | 3.8 | 261 / 253 / 347 / 408 | 89 | 20 |

Against the Python models at the same camera: tiles 0.00% of pixels differ (6 frames);
bitmap 0.53-0.60% (6 autopilot + 4 manual frames), which is the integer screen clip differing
from the model's float clip and the model's hairline cracks.
