# Ascent: a Descent demake for the Mega CD

A Descent-style, six-degrees-of-freedom tunnel flyer whose walls are drawn entirely
with 8x8 background tiles. Target: Mega CD, run on a MegaSD, plus a browser emulator
for quick testing.

Read docs/design.md before changing the renderer. Sean prefers plain, direct prose.

## State
- SPIKE CLOSED (2026-12-25). Conclusions in docs/findings.md. A Descent-speed game
  is not viable on Mega CD; the textured portal engine (disc_tests/flight_tex) suits a
  slower game. The rest of this file is the history of how we got there.
- prototype/index.html is a working JS prototype and the reference for behaviour.
  Open it in a browser. It has switches for each technique.
- tools/measure_reuse.py measures work per frame and checks results against true rays.
- disc/ is the Mega CD program (Megadev, assembly). It currently boots, runs both CPUs
  and passes a sub-CPU-drawn tilemap through 2M Word RAM once per vblank. Checked in
  headless Genesis Plus GX and EmulatorJS; not yet on the MegaSD.
- Build and test instructions: docs/dev-setup.md. `run.bat` builds and opens RetroArch.
- harness/ runs 68000 kernels on a cycle-exact core against prototype data
  (harness/README.md). Edge walks measured at about 1.2M cycles a frame: see design.md.
- Every fps figure in docs/design.md is an ESTIMATE from guessed cycle costs, not a
  measurement. Do not quote them as measured.

## Plan, riskiest first
1. A disc that boots, runs code on both CPUs and shows a test pattern. Check it in the
   browser emulator and on the MegaSD.
2. Face drawing and edge sums in 68000 assembly for the sub CPU. Count real cycles and
   check output against the JS prototype. This decides whether 25-30fps is real.
3. Full renderer with controls and a frame counter.
4. One robot scaled and rotated by the CD graphics chip.
5. Sound, shooting, proper levels.

Before or during step 2, try following each edge line across the screen once instead of
solving it separately per tile side. Edge sums are the largest cost (about 630 a frame).

## Rules
- The renderer takes camera + map in and gives a tile list out. It must never touch the
  VDP, so it can run on either CPU.
- Never commit a console BIOS. The person testing supplies their own.
- Commit as Sean's Dubit git identity (the global one on this machine).
- No licence file: the repo stays at GitHub's default (all rights reserved).
- It's an open Descent demake, but nothing from the real game goes in: no assets, no
  converted levels. Original maps are loose inspiration only. All art and sound is new.
- private/ is git-ignored and holds Sean's reference copy of Descent (run
  `private/descent/Play Descent.bat`) and any files for Sean to look at.
- bios/ holds Sean's own BIOS dumps (EU Model 1 v1.00 is his console's). Never commit
  or distribute them. A public browser build will need a way to boot without a Sega BIOS.
