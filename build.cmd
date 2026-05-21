@echo off
REM Build PixelForge.rbxmx and copy it into the Studio plugins folder.

setlocal
set OUT=PixelForge.rbxmx
set PLUGIN_DIR=%LOCALAPPDATA%\Roblox\Plugins

echo Building %OUT%...
rojo build default.project.json -o %OUT%
if errorlevel 1 (
    echo Build failed.
    exit /b 1
)

if not exist "%PLUGIN_DIR%" mkdir "%PLUGIN_DIR%"
copy /Y %OUT% "%PLUGIN_DIR%\%OUT%"
if errorlevel 1 (
    echo Failed to copy to %PLUGIN_DIR%.
    exit /b 1
)
echo.
echo Installed: %PLUGIN_DIR%\%OUT%
echo Restart Studio (or close + reopen the open place) to pick it up.
endlocal
