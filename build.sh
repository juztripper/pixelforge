#!/usr/bin/env bash
# Build PixelForge.rbxmx and copy it into the Studio plugins folder.
set -euo pipefail

OUT="PixelForge.rbxmx"

# Detect plugin folder per OS.
case "$(uname -s)" in
    Darwin)
        PLUGIN_DIR="$HOME/Documents/Roblox/Plugins"
        ;;
    Linux)
        # Studio doesn't run natively on Linux, but support running this
        # from WSL or for headless build environments.
        PLUGIN_DIR="${PLUGIN_DIR:-$HOME/Roblox/Plugins}"
        ;;
    MINGW*|MSYS*|CYGWIN*)
        PLUGIN_DIR="$LOCALAPPDATA/Roblox/Plugins"
        ;;
    *)
        echo "Unknown OS: $(uname -s). Set PLUGIN_DIR manually." >&2
        exit 1
        ;;
esac

echo "Building $OUT..."
rojo build default.project.json -o "$OUT"

mkdir -p "$PLUGIN_DIR"
cp "$OUT" "$PLUGIN_DIR/$OUT"
echo
echo "Installed: $PLUGIN_DIR/$OUT"
echo "Restart Studio (or close + reopen the open place) to pick it up."
