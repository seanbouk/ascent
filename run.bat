@echo off
rem Build a disc in WSL and run it in RetroArch (Genesis Plus GX) with the BIOS from bios\.
rem   run.bat                         build and run the main disc (disc\)
rem   run.bat nobuild                 run the last build of the main disc
rem   run.bat flight_bitmap [nobuild] flight spike A: portal front end + flat-shaded bitmap
rem   run.bat flight_tiles [nobuild]  flight spike B: portal front end + 8x8 edge tiles
rem   run.bat flight_tex [nobuild]    texture spike: walls texture-mapped by the graphics ASIC
rem Flight controls (pad): d-pad turn, B thrust, C reverse, A + left/right roll,
rem A + up/down slide up/down, Start toggles autopilot (on at boot).
setlocal
cd /d "%~dp0"
set DISC=ascent
set BUILD=bash tools/build.sh
set NOBUILD=
if /i "%~1"=="nobuild" set NOBUILD=1
if /i "%~1"=="flight_bitmap" ( set DISC=flight_bitmap& set BUILD=bash disc_tests/common/build_flight.sh bitmap )
if /i "%~1"=="flight_tiles" ( set DISC=flight_tiles& set BUILD=bash disc_tests/common/build_flight.sh tiles )
if /i "%~1"=="flight_tex" ( set DISC=flight_tex& set BUILD=bash disc_tests/flight_tex/build_tex.sh )
if /i "%~2"=="nobuild" set NOBUILD=1
if not defined NOBUILD (
  wsl -d Ubuntu-24.04 -u dev -- %BUILD%
  if errorlevel 1 ( echo Build failed. & pause & exit /b 1 )
)
if not exist "bios\bios_CD_E.bin" ( echo Missing bios\bios_CD_E.bin - copy your EU Mega CD BIOS there. & pause & exit /b 1 )
if not exist build mkdir build
> build\retroarch-ascent.cfg echo system_directory = "%~dp0bios"
>> build\retroarch-ascent.cfg echo savefile_directory = "%~dp0build"
>> build\retroarch-ascent.cfg echo savestate_directory = "%~dp0build"
>> build\retroarch-ascent.cfg echo pause_nonactive = "false"
start "" "C:\RetroArch-Win64\retroarch.exe" -L "C:\RetroArch-Win64\cores\genesis_plus_gx_libretro.dll" --appendconfig "%~dp0build\retroarch-ascent.cfg" "%~dp0build\%DISC%.iso"
