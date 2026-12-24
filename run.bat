@echo off
rem Build the disc in WSL and run it in RetroArch (Genesis Plus GX) with the BIOS from bios\.
rem   run.bat          build, then run
rem   run.bat nobuild  run the last build
setlocal
cd /d "%~dp0"
if /i not "%~1"=="nobuild" (
  wsl -d Ubuntu-24.04 -u dev -- bash tools/build.sh
  if errorlevel 1 ( echo Build failed. & pause & exit /b 1 )
)
if not exist "bios\bios_CD_E.bin" ( echo Missing bios\bios_CD_E.bin - copy your EU Mega CD BIOS there. & pause & exit /b 1 )
if not exist build mkdir build
> build\retroarch-ascent.cfg echo system_directory = "%~dp0bios"
>> build\retroarch-ascent.cfg echo savefile_directory = "%~dp0build"
>> build\retroarch-ascent.cfg echo savestate_directory = "%~dp0build"
>> build\retroarch-ascent.cfg echo pause_nonactive = "false"
start "" "C:\RetroArch-Win64\retroarch.exe" -L "C:\RetroArch-Win64\cores\genesis_plus_gx_libretro.dll" --appendconfig "%~dp0build\retroarch-ascent.cfg" "%~dp0build\ascent.iso"
