# Development setup

Everything builds in WSL (Ubuntu-24.04, user `dev`). Run the scripts from Git Bash with
`MSYS_NO_PATHCONV=1 wsl -d Ubuntu-24.04 -u dev -- bash tools/<script>`.

## Toolchain
- Compiler: Ubuntu's `gcc-m68k-linux-gnu` and `binutils-m68k-linux-gnu` (GCC 13.3), used
  bare-metal. Also `genisoimage` for the disc image.
- Framework: [Megadev](https://github.com/drojaazu/megadev) (MIT), cloned to
  `~/src/megadev` and pinned in `tools/build.sh`. We use its build system, boot sector,
  security block, register definitions and Sub CPU BIOS calls. We set up the VDP
  ourselves and don't use the Main CPU Boot ROM library.
- `tools/build.sh` builds `disc/` into `build/ascent.iso` and `build/ascent.cue` (EU/PAL by
  default; `REGION=US VIDEO=NTSC` for the US build). Copy both files to the MegaSD.

## Testing
- Day to day: double-click `run.bat` (or `run.bat nobuild`). It builds in WSL and opens
  the disc in RetroArch (`C:\RetroArch-Win64`, Genesis Plus GX core from the libretro
  buildbot) with `bios/` as the system folder. It keeps running when unfocused.
- `tools/shoot.sh [frames]` boots the ISO headless in a Genesis Plus GX libretro core
  (built from source in `~/src/Genesis-Plus-GX`) via `tools/emu/retro_run.py` and saves
  `private/shots/last.png`. `retro_run.py` can also press buttons on given frames.
- Browser: `python tools/web/serve.py`, then open http://localhost:8642/tools/web/ .
  It runs EmulatorJS (Genesis Plus GX core) from its CDN with `build/ascent.iso` and
  `bios/bios_CD_E.bin`.
- BIOS: Sean's own dumps live in the git-ignored `bios/`. The emulators want the EU one
  named `bios_CD_E.bin` (copied to `~/ascent-emu/system` for the headless runner).
