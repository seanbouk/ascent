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

## Speed work on the bitmap disc (same lap, frames 1300-4300; emulator timing)

| Change | Images/s overall | per image: median / worst 10% / worst | Sub CPU ms mean / median / 90% / max |
|---|---|---|---|
| Spike as first built | 6.5 | 6.2 / 4.5 / 3.3 | 156 / 148 / 226 / 295 |
| Movement once per image, cached box (18.3 -> 1.2ms) | 7.9 | 8.3 / 5.0 / 3.6 | 132 / 122 / 198 / 271 |
| Front end in C (`fe.c`), writes the filler list directly | 8.6 | 8.3 / 5.6 / 4.5 | 120 / 113 / 178 / 219 |
| Window clip, vertex/projection, camera-space clip in asm; 1px crack fix; window fix | 9.4 | 10.0 / 6.2 / 5.0 | 111 / 105 / 165 / 198 |

Now: front end 65ms mean, fill 45ms, movement 1.2ms, waiting for the main CPU 0.2ms.

- `fe.c` (+ `clipw.s`, `vtxa.s`, `frusta.s`): the portal front end for the bitmap disc. Exact
  window clipping (polygons tile the screen). `WCLIP=1` (window's bounding rectangle) and
  `WCLIP=2` (no window clip, painter's order) both rendered these frames correctly but were
  slower (119 and 90ms against 86ms in the harness), so exact stays. `OLDFE=1` builds the
  harness's `portal.s` front end instead.
- `fe_check.sh` runs `fe.c` on the harness's Moira core for the 19 exported cameras and compares
  its picture with the Python model (0.03% of pixels differ, worst frame 0.10%), with a profile.
- `fill_bm.s`: `harness/bitmap/kernels/fill.s` with spans one pixel wider on the right, which
  closes the hairline cracks between neighbours (boundaries move by up to a pixel).
- `fill2.s`: a row-span filler (left edges only, sorted per row; crack-free by construction).
  Correct, but 60ms against the two-edge filler's 46ms, because of the per-row sort and the
  per-span cost on the 68000; not used.
- Window vertices closer than 1/8 px are merged (`window_make`): an almost zero-length window
  edge has no reliable direction and was cutting away whole boxes.
