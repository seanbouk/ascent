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
- `tools/export_vectors.py`, `tools/export_walks.py`: patch the prototype while
  it loads, without touching the file, and record real inputs and outputs.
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

## Caveats

- Zero wait states is assumed.
- The walk's surface test is one table read from a per-frame table of surface
  ids. The prototype's `surf()` (colour, open neighbour, distance shade, seams)
  would cost more in real code, perhaps 40–80 cycles a step. That figure is a
  guess.
- The walk takes its starting cell from the prototype. A real renderer has it
  from the corner's known face.
- In `walk_k2` and `walk_k3`, crossings that are equal at K bits are taken in a
  fixed order, which occasionally changes the slot. K=4 gave no errors here.
