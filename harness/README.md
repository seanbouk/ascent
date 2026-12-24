# Cycle-counting harness

Runs 68000 routines on a cycle-exact 68000 core (Moira) and checks their output
against the JS prototype. The goal is to replace the guessed cycle costs in
`docs/design.md` with measured ones before the renderer is written for real.

What "measured" means here: cycles counted by Moira for these exact instruction
streams, using the 68000's published timings. Moira is cycle exact for the
68000, and the counts match a hand count from the timing tables. What is still
assumed: the memory has **zero wait states**. That is a guess for the Mega CD
sub CPU running from program RAM and must be checked against the hardware docs.
Use `--wait` to try other figures.

## Build and run

You need WSL Ubuntu with `gcc-m68k-linux-gnu`, `binutils-m68k-linux-gnu`, `g++`,
`cmake` and `git`, plus Windows Python with Playwright and Chrome for the
export step. Moira is cloned at build time into `~/ascent-harness/Moira`,
pinned to a known commit (MIT licence). Nothing from it is copied into this repo.

1. Export test data from the prototype (Windows, from the repo root):

       python harness/tools/export_vectors.py     # every crossing test, 150 frames
       python harness/tools/export_walks.py       # whole extent() walks, every 8th frame
       python harness/tools/export_frames.py      # corner grids and eh/ev, every 8th frame

2. Build and check (WSL, from the repo root):

       bash harness/run.sh

   `harness/build.sh` builds on its own. Anything after `run.sh` is passed to
   m68kcall, e.g. `bash harness/run.sh --wait 0:80000:2`.

Generated files go in `harness/build/`, which git ignores.

## Pieces

- `src/m68kcall.cpp`: the runner. 512KB of flat RAM at 0, like sub CPU program
  RAM. It loads a flat binary, then reads one call per input line: data
  registers in hex, optional `| address registers`, and optional
  `@ADDR=HEXBYTES` memory writes. For each call it jumps to the entry point
  with a return address on the stack, runs until the routine returns, and
  prints `cycles waits d0..d7`. Cycles include the final RTS (16); the check
  scripts subtract it, because inline code wouldn't have one.
  `--wait START:END:N` adds N cycles to every bus access in a region. This is
  a simple per-access model, not true bus timing.
- `kernels/edge.s`: the edge-crossing slot, in three versions.
- `kernels/walk.s`: the whole `extent()` walk from one corner (rough first version).
- `kernels/frame.s`: the whole frame's edge pass with shared setup, built for K=4 and K=6.
- `tools/export_vectors.py`, `tools/export_walks.py`: patch the prototype while
  it loads, without touching the file, and record real inputs and outputs.
- `tools/export_frames.py`, `tools/frame_check.py`: the same for whole frames.
- `tools/edge_check.py`, `tools/walk_check.py`: build the fixed-point inputs,
  run the kernels and compare.

## Fixed-point formats

From the prototype's real values over 150 frames of autopilot:

| Value | Seen | Format |
|---|---|---|
| Ray direction components D | below 1.47 (1.53 is the limit at the screen corners) | s1.14 word |
| Distance from camera to a grid plane, pl and g | below 16 (24 is the map size) | s7.8 word |
| F = D·pl − D·g | below 2 here, 73 at most | s9.22 long, exact |
| F1 − F2 when a crossing is on the side | 0.00026 to 0.84 | |

With the camera position in 8.8, pl and g are exact: an integer grid
coordinate minus the camera. So F is an exact product of two words, and
`muls.w` computes it with no rounding.

## Results (Moira, zero wait states, 12.5MHz)

Edge-crossing slot, 207,792 crossing tests from the prototype:

| Kernel | Wrong vs exact | Avg cycles | Avg when crossing | Worst |
|---|---|---|---|---|
| `edge_cmp`: compare and subtract, no divide | 0% | 97 | 124 | 140 |
| `edge_divu`: normalise, then DIVU | 0.008% | 225 | 357 | 384 |
| `edge_divs`: normalise, then DIVS | 0.008% | 235 | 375 | 402 |
| `edge_full`: 4 MULS for F1 and F2, then `edge_cmp` | 0% | 333 | 360 | 376 |

Whole `extent()` walks: 12,445 from 19 frames, 655 a frame. 93% take
exactly one step.

| Kernel | Wrong vs exact | Avg cycles | Worst | Cycles a frame | ms a frame |
|---|---|---|---|---|---|
| `walk_k2` (2-bit crossing order) | 0.024% | 1787 | 2320 | 1.17M | 94 |
| `walk_k4` | 0% | 1861 | 2530 | 1.22M | 98 |
| `walk_k6` | 0% | 1935 | 2728 | 1.27M | 101 |
| `walk_pre_k4`: setup values supplied ready-made | 0% | 514 | 1170 | 0.34M | 27 |

"Wrong vs exact" compares with the same calculation done in exact fractions on
the same fixed-point inputs. Against the JS floats, about 1.7% of crossing
tests and 2.7% of walks land in a different slot. Nearly all of that comes from
snapping the camera to 1/256 of a block, which is the same as viewing from a
camera up to 1/512 of a block away. At 12 fractional bits the difference
drops to 0.1%. It isn't an error, but the renderer must use one snapped camera
everywhere.

## Whole-frame edge pass (`kernels/frame.s`)

One 68000 call does a frame's whole edge stage, as the prototype's
cross()/crossAt()/extent() do. Its input is the corner grid the visibility
stage produces (37x25 corners: surface id, face, colour, block, shade, near
flag, face-list slot), the camera and the map. Its output is the crossing
pixel on every one of the 1788 tile sides. Every cycle counts:
- per-frame tables;
- the scan over all sides;
- per-corner and per-face setup;
- the walks themselves;
- the surface tests;
- combining the two walks of a side.

`m68kcall --profile` splits the cycles by code region.

How it shares work:
- **Rays**: D at corner (i,j) is Dcol[i] + Drow[j], two tables built by adds.
- **Per corner, once a frame**: F at the corner's own cell lines (4 MULS) and the step constants.
- **Per face, once a frame**: the distance terms for shading (3 MULS).
- **Per side**: the change in F along the side is read from a per-frame table built by adds.
- **Step direction**: found by testing the cell's two grid lines, with no multiplies.
- **Stepping**: constant adds.

The surface test follows the prototype's `surfAt()`:
- the new block is solid and the same colour (one map read);
- the neighbour on the face side is open (one map read);
- neither cell is close enough for seam lines;
- the distance shade matches. Squared distance is kept up to date with adds and checked against two thresholds.

The map is static per level: 1 byte a cell, 26KB here with padding. The shade
thresholds are constant. The only per-frame state is the camera-dependent
values above.

Results over 19 frames (Moira, zero wait states, 12.5MHz):

| | K=4 | K=6 |
|---|---|---|
| Sides wrong vs the Python model of the same integer algorithm | 0 | 0 |
| Wrong vs exact fractions | 1.18% of edges | 0.24% |
| Different from the JS | 3.61% | 2.73% |
| Exact vs JS (from quantising the camera and rays) | 2.69% | 2.69% |
| **Cycles a frame, average** | **1.91M (153ms)** | **1.96M (157ms)** |
| Worst frame | 2.28M (182ms) | 2.34M (188ms) |

Where the K=4 time goes, per frame:

| Region | Cycles | ms | Per unit |
|---|---|---|---|
| Tables (rays, side steps) | 22k | 1.8 | |
| Scan of 1788 sides | 256k | 20.5 | 143 a side |
| Corner setup (445 corners) | 597k | 47.7 | about 1320 a corner |
| Face setup (105 faces) | 83k | 6.6 | about 490 a face |
| Walk setup (655 walks) | 717k | 57.4 | about 1095 a walk |
| Stepping (323 steps) | 58k | 4.6 | |
| Surface tests | 40k | 3.2 | |
| Combine (490 edges, 33 depth compares) | 139k | 11.1 | about 283 an edge |

What this shows:
- **Per-corner sharing barely helps.** 445 corners serve 655 walks, so each
  corner's setup is used about 1.5 times. Edges are sparse: most corners that
  start a walk start only one or two.
- **Setup dominates, and it isn't the multiplies.** Corner setup does 4 MULS
  (about 280 cycles). The other ~1000 cycles are reading and storing fields.
  Walk setup runs up to four restoring divisions (two lines on two axes) and
  copies state for the loop.
- **The walks themselves are cheap.** Stepping and the realistic surface test
  together cost 98k cycles (8ms). Only 323 steps happen a frame.
- **Following lines would share much more.** The 655 walks end at only 68
  distinct edge lines a frame (a grid line within a surface plane), about 7
  edges per line, compared with 1.5 walks per corner.
- **The code isn't tuned.** The scan keeps its counters in memory (143 cycles
  a side; about 40 is reachable). Walk setup could pick its line with a sign
  test instead of a second division. I'd expect such fixes to cut maybe a
  third, which isn't enough to change the conclusion. That's an estimate.

`frame_check.py` also runs the algorithm in Python with exact fractions. K=4
loses accuracy mostly where the two walks of a side are averaged. K=6 brings
that down to 0.24% for about 3% more time.

## The rest of the frame: guesses, not measured

The work counts come from the prototype (150 frames of autopilot). The
per-unit cycle costs are GUESSES based on the instruction costs measured
above: MULS about 60–70 cycles, a divide about 140–160, a restoring
division at K=4 about 100.

| Stage | Prototype count a frame | Guessed cycles | Guessed ms |
|---|---|---|---|
| Rays (corners not covered by known faces) | 63 rays, 502 grid steps | ~1300 a ray: 80k | ~6.5 |
| Faces (redraw known faces, fill covered corners) | 122 drawn, 18 culled, 962 corner fills | 200k–540k, depending on whether fills avoid a divide per corner | 15–45 |
| Tile emission (pick tiles, write both planes) | 864 tiles | 150–250 a tile: 130k–215k | 10–17 |
| Edges, measured as above | 490 edges | 1.91M | 153 |
| Edges, following each line once (guess) | 68 lines, 490 edges | ~230k–250k | ~18–20 |

## Caveats

- Zero wait states is assumed.
- `walk.s` only (`frame.s` has the realistic test): the walk's surface test is one table read from a per-frame table of surface
  ids. The prototype's `surf()` (colour, open neighbour, distance shade, seams)
  would cost more in real code, perhaps 40–80 cycles a step. That figure is a
  guess.
- The walk takes its starting cell from the prototype. A real renderer has it
  from the corner's known face.
- In `walk_k2` and `walk_k3`, crossings that are equal at K bits are taken in a
  fixed order, which occasionally changes the slot. K=4 gave no errors here.
