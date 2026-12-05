@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

echo ============================================================
echo   Buckshot Roulette NX - Tachyon's Laboratory Pack Builder
echo ============================================================
echo.

:: Find Python
set "PY="
where py >nul 2>&1 && (
    py -3 --version >nul 2>&1 && set "PY=py -3"
)
if "%PY%"=="" (
    where python >nul 2>&1 && set "PY=python"
)
if "%PY%"=="" (
    echo [ERROR] Python 3 was not found in PATH.
    echo Install Python 3 from https://www.python.org/downloads/ and check "Add Python to PATH".
    pause
    exit /b 1
)

:: Find Buckshot Roulette.exe
set "GAME_EXE="
for %%P in (
    "C:\Program Files (x86)\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows\Buckshot Roulette.exe"
    "C:\Program Files\Steam\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows\Buckshot Roulette.exe"
    "D:\SteamLibrary\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows\Buckshot Roulette.exe"
    "E:\SteamLibrary\steamapps\common\Buckshot Roulette\Buckshot Roulette_windows\Buckshot Roulette.exe"
) do (
    if exist %%P if "!GAME_EXE!"=="" set "GAME_EXE=%%~P"
)
if "%GAME_EXE%"=="" (
    echo Steam default path not found.
    set /p "GAME_EXE=Drag and drop Buckshot Roulette.exe here and press Enter: "
    set "GAME_EXE=!GAME_EXE:"=!"
)
if not exist "%GAME_EXE%" (
    echo [ERROR] File not found: "%GAME_EXE%"
    pause
    exit /b 1
)

:: Find mod directory (dragged onto .bat, local folder, or prompt)
set "MOD_DIR=%~1"
if "%MOD_DIR%"=="" (
    if exist "%~dp0Buckshot Roulette_windows\override.cfg" set "MOD_DIR=%~dp0Buckshot Roulette_windows"
)
if "%MOD_DIR%"=="" (
    echo.
    set /p "MOD_DIR=Drag and drop the mod folder (Buckshot Roulette_windows) here and press Enter: "
    set "MOD_DIR=!MOD_DIR:"=!"
)
if not exist "%MOD_DIR%\override.cfg" (
    if exist "%MOD_DIR%\Buckshot Roulette_windows\override.cfg" (
        set "MOD_DIR=%MOD_DIR%\Buckshot Roulette_windows"
    ) else (
        echo [ERROR] Could not find override.cfg in "%MOD_DIR%".
        echo Make sure you select the extracted "Buckshot Roulette_windows" folder from the mod.
        pause
        exit /b 1
    )
)

:: Optional NRO for icon injection
set "NRO_ARG="
if exist "%~dp0out\buckshot_roulette.nro" set "NRO_ARG=--icon-nro "%~dp0out\buckshot_roulette.nro""
if "%NRO_ARG%"=="" if exist "%~dp0buckshot_roulette.nro" set "NRO_ARG=--icon-nro "%~dp0buckshot_roulette.nro""

echo.
echo Game EXE : %GAME_EXE%
echo Mod Dir  : %MOD_DIR%
echo Output   : %~dp0out\buckshot_roulette.pck
echo.

%PY% "%~dp0tools\make_switch_pck.py" "%GAME_EXE%" "%~dp0out\buckshot_roulette.pck" --mod-dir "%MOD_DIR%" %NRO_ARG%
if errorlevel 1 (
    echo.
    echo [ERROR] Build failed. Check the message above.
    pause
    exit /b 1
)

echo.
echo ============================================================
echo   Done! Copy out\buckshot_roulette.pck (and buckshot_roulette.nro)
echo   to sdmc:/switch/buckshot_roulette/ on your Switch SD card.
echo ============================================================
pause
