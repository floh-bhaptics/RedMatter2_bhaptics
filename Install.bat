@echo off
setlocal EnableDelayedExpansion

echo ================================================
echo  RedMatter2_bhaptics
echo  bHaptics mod for Red Matter 2
echo ================================================
echo.

set "MOD_NAME=RedMatter2_bhaptics"
set "STEAM_SUBDIR=steamapps\common\Red Matter 2\hypnos\Binaries\Win64"
set "GAME_EXE=RedMatter2.exe"

:: -- Locate the game ----------------------------------------------------------

set "GAME_DIR="

if exist "C:\Program Files (x86)\Steam\!STEAM_SUBDIR!\!GAME_EXE!" (
    set "GAME_DIR=C:\Program Files (x86)\Steam\!STEAM_SUBDIR!"
)
for %%D in (C D E F G H I J K) do (
    if exist "%%D:\SteamLibrary\!STEAM_SUBDIR!\!GAME_EXE!" (
        set "GAME_DIR=%%D:\SteamLibrary\!STEAM_SUBDIR!"
    )
)

if not defined GAME_DIR (
    echo Could not find the game automatically.
    echo Please enter the full path to the game's Win64 folder.
    echo Example: D:\SteamLibrary\!STEAM_SUBDIR!
    echo.
    set /p "GAME_DIR=Path: "
)

if not exist "!GAME_DIR!\!GAME_EXE!" (
    echo ERROR: !GAME_EXE! not found in:
    echo   !GAME_DIR!
    echo Please re-run the installer and enter the correct path.
    pause
    exit /b 1
)

echo Game found at:
echo   !GAME_DIR!
echo.

:: -- Check UE4SS is installed --------------------------------------------------

if not exist "!GAME_DIR!\dwmapi.dll" (
    echo ERROR: UE4SS v3.0.1 does not appear to be installed.
    echo Please install UE4SS first:
    echo   1. Download https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip
    echo   2. Extract the zip into:
    echo      !GAME_DIR!
    echo   3. Re-run this installer.
    echo.
    pause
    exit /b 1
)

echo UE4SS detected.
echo.

:: -- Copy mod files ------------------------------------------------------------

set "MOD_DIR=!GAME_DIR!\Mods\!MOD_NAME!\Scripts"

echo Installing mod files to:
echo   !MOD_DIR!
echo.

if not exist "!MOD_DIR!" mkdir "!MOD_DIR!"

copy /Y "%~dp0scripts\main.lua"         "!MOD_DIR!\" > nul
copy /Y "%~dp0lib\bhaptics_library.dll" "!MOD_DIR!\" > nul
copy /Y "%~dp0lib\bhaptics_wrapper.dll" "!MOD_DIR!\" > nul
copy /Y "%~dp0lib\game_thread.dll" "!MOD_DIR!\" > nul
copy /Y "%~dp0lib\memory_reader.dll" "!MOD_DIR!\" > nul

:: Settings that UE4SS needs for this game
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ue4ss\configure_ue4ss.ps1" -GameWin64 "!GAME_DIR!"
if errorlevel 1 echo WARNING: UE4SS could not be configured, the game may run worse.
echo.

echo Mod files copied.
echo.

:: -- Update mods.txt -----------------------------------------------------------

set "MODS_TXT=!GAME_DIR!\Mods\mods.txt"

if not exist "!MODS_TXT!" (
    echo Creating mods.txt...
    echo !MOD_NAME! : ^1> "!MODS_TXT!"
    echo Done.
) else (
    findstr /i /c:"!MOD_NAME!" "!MODS_TXT!" > nul
    if !errorlevel! == 0 (
        echo mods.txt: !MOD_NAME! entry already present.
    ) else (
        powershell -NoProfile -Command "$f='!MODS_TXT!'; $l=@(Get-Content $f); $i=[Array]::FindIndex([string[]]$l,[Predicate[string]]{param($x) $x -match 'Built-in keybinds'}); if($i -lt 0){$l+='!MOD_NAME! : 1'}elseif($i -eq 0){$l=@('!MOD_NAME! : 1')+$l}else{$l=$l[0..($i-1)]+'!MOD_NAME! : 1'+$l[$i..($l.Count-1)]}; Set-Content $f $l"
        echo mods.txt: !MOD_NAME! entry added.
    )
)

echo.
echo ================================================
echo  Installation complete!
echo  Start the bHaptics Player, then launch the game
echo  normally and listen for the heartbeat.
echo ================================================
echo.
pause
