#!/bin/bash
# Build the disc in WSL. From Git Bash: MSYS_NO_PATHCONV=1 wsl -d Ubuntu-24.04 -u dev -- bash tools/build.sh [REGION=EU] [clean]
set -euo pipefail
MEGADEV_COMMIT=7a7246c
cd "$(dirname "$0")/../disc"
if [ ! -d "$HOME/src/megadev" ]; then
  git clone -q https://github.com/drojaazu/megadev "$HOME/src/megadev"
  git -C "$HOME/src/megadev" checkout -q "$MEGADEV_COMMIT"
fi
make clean >/dev/null; make "$@" all
mkdir -p ../build
cp ascent.iso ../build/
printf 'FILE "ascent.iso" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n' > ../build/ascent.cue
echo "built build/ascent.iso and build/ascent.cue"
