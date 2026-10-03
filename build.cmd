@echo off
REM Build PixelForge.rbxmx and copy it into the Studio plugins folder.

setlocal
set OUT=PixelForge.rbxmx
REM "build.cmd itch" builds the itch.io edition: the same raw src\ plus
REM itch\DirectUpload.luau (CreateAssetAsync works only in locally installed
REM plugins, so the Creator Store build never contains it).
set PROJECT=default.project.json
if /i "%~1"=="itch" set PROJECT=itch.project.json
set PLUGIN_DIR=%LOCALAPPDATA%\Roblox\Plugins
set ROBLOX_USER_ROOT=%LOCALAPPDATA%\Roblox

echo Building %OUT%...
REM Ship src\ directly: human-readable, fully commented Luau, no tooling
REM processing (a comment-free, processed plugin reads as obscured code to the
REM Creator Store scanner). src\ is kept free of risky API/domain literals.
echo Project: %PROJECT%
rojo build %PROJECT% -o %OUT%
if errorlevel 1 (
    echo Build failed.
    exit /b 1
)

REM Store-safety gate: refuse to install a Creator Store build that contains an
REM API the store scanner has disabled PixelForge for (see AGENTS.md).
if /i "%PROJECT%"=="default.project.json" (
    findstr /C:"loadstring" /C:"InsertService" /C:"LoadAsset" /C:"CreateEditableMesh" /C:"CreateMeshPart" /C:"getfenv" /C:"setfenv" /C:"LinkedSource" /C:"CreateAssetAsync" /C:"PromptCreateAsset" %OUT% >nul
    if not errorlevel 1 (
        echo STORE SAFETY: forbidden API text found in %OUT%. Not installing.
        exit /b 1
    )
    echo Store safety check passed.
)

if not exist "%PLUGIN_DIR%" mkdir "%PLUGIN_DIR%"
copy /Y %OUT% "%PLUGIN_DIR%\%OUT%"
if errorlevel 1 (
    echo Failed to copy to %PLUGIN_DIR%.
    exit /b 1
)
echo.
echo Installed: %PLUGIN_DIR%\%OUT%

echo.
set "RESET="
set /p "RESET=Reset PixelForge plugin memory (saved settings)? [y/N] "
if /i "%RESET%"=="y" goto :reset_mem
if /i "%RESET%"=="yes" goto :reset_mem
goto :end_mem

:reset_mem
where powershell >nul 2>&1
if errorlevel 1 (
    echo   PowerShell not found - cannot reset automatically.
    echo   Open %ROBLOX_USER_ROOT%\^<userId^>\InstalledPlugins\0\settings.json
    echo   and remove every key starting with "PixelForge_".
    goto :end_mem
)
powershell -NoProfile -ExecutionPolicy Bypass -Command "$root = $env:ROBLOX_USER_ROOT; if (-not (Test-Path $root)) { Write-Host ('  ' + $root + ' not found - nothing to reset.'); exit }; $files = @(Get-ChildItem -Path $root -Recurse -Filter 'settings.json' -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match '\\InstalledPlugins\\0\\settings\.json$' }); if ($files.Count -eq 0) { Write-Host '  No plugin settings file found - nothing to reset.'; exit }; foreach ($f in $files) { $j = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json; $keys = @($j.PSObject.Properties.Name | Where-Object { $_ -like 'PixelForge_*' }); foreach ($k in $keys) { $j.PSObject.Properties.Remove($k) }; if ($keys.Count -gt 0) { ($j | ConvertTo-Json -Compress -Depth 100) | Set-Content -LiteralPath $f.FullName -NoNewline }; Write-Host ('  ' + $f.FullName + ': removed ' + $keys.Count + ' PixelForge_* key(s)') }"

:end_mem
echo.
echo Restart Studio (or close + reopen the open place) to pick it up.
endlocal
