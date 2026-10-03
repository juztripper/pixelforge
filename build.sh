#!/usr/bin/env bash
# Build PixelForge.rbxmx and copy it into the Studio plugins folder.
set -euo pipefail

OUT="PixelForge.rbxmx"
# `./build.sh itch` builds the itch.io edition: the same raw src/ plus
# itch/DirectUpload.luau (CreateAssetAsync works only in locally installed
# plugins, so the Creator Store build never contains it).
PROJECT="default.project.json"
if [ "${1:-}" = "itch" ]; then PROJECT="itch.project.json"; fi

# Detect plugin folder + Roblox user data root per OS.
case "$(uname -s)" in
    Darwin)
        PLUGIN_DIR="$HOME/Documents/Roblox/Plugins"
        ROBLOX_USER_ROOT="$HOME/Documents/Roblox"
        ;;
    Linux)
        # Studio doesn't run natively on Linux, but support running this
        # from WSL or for headless build environments.
        PLUGIN_DIR="${PLUGIN_DIR:-$HOME/Roblox/Plugins}"
        ROBLOX_USER_ROOT="${ROBLOX_USER_ROOT:-$HOME/Roblox}"
        ;;
    MINGW*|MSYS*|CYGWIN*)
        PLUGIN_DIR="$LOCALAPPDATA/Roblox/Plugins"
        ROBLOX_USER_ROOT="$LOCALAPPDATA/Roblox"
        ;;
    *)
        echo "Unknown OS: $(uname -s). Set PLUGIN_DIR manually." >&2
        exit 1
        ;;
esac

echo "Building $OUT..."
# This workspace may live on a volume where macOS stores file metadata in
# AppleDouble sidecars (src/._*.luau). Rojo treats those sidecars as source
# files and rejects their binary payload, so clear them immediately before
# every build. They contain no project data and are already gitignored.
while IFS= read -r sidecar; do
    echo "Removing macOS metadata sidecar: $sidecar"
    rm -f "$sidecar"
done < <(find src -type f -name '._*' -print)

# Ship src/ directly: human-readable, fully commented Luau with no tooling
# processing. (We previously stripped comments via darklua, but a comment-free,
# tool-processed plugin reads as obscured/untrustworthy code to the Creator
# Store scanner; transparent human-readable source is what the policy asks for.
# src/ is kept free of risky API/domain literals in both code AND comments.)
echo "Project: $PROJECT"
rojo build "$PROJECT" -o "$OUT"

# Store-safety gate: refuse to install a Creator Store build that contains an
# API/pattern the store scanner has disabled PixelForge for (see AGENTS.md).
if [ "$PROJECT" = "default.project.json" ]; then
    FORBIDDEN='loadstring|InsertService|LoadAsset|CreateEditableMesh|CreateMeshPart|getfenv|setfenv|LinkedSource|CreateAssetAsync|PromptCreateAsset'
    if grep -Eq "$FORBIDDEN" "$OUT"; then
        echo "STORE SAFETY: forbidden API text found in $OUT:" >&2
        grep -Eo "$FORBIDDEN" "$OUT" | sort | uniq -c >&2
        exit 1
    fi
    if grep -Eo 'https?://[^"< ]+' "$OUT" | grep -Ev '^http://localhost|^https://www\.flaticon\.com' | grep -q .; then
        echo "STORE SAFETY: a non-localhost URL is in $OUT." >&2
        exit 1
    fi
    echo "Store safety check passed."
fi

mkdir -p "$PLUGIN_DIR"
cp "$OUT" "$PLUGIN_DIR/$OUT"
echo
echo "Installed: $PLUGIN_DIR/$OUT"

# Optionally wipe persisted plugin state (PixelForge_* keys live in a
# settings.json shared with other local plugins, so we surgically remove
# only our keys instead of deleting the file).
if [[ -t 0 ]]; then
    echo
    read -r -p "Reset PixelForge plugin memory (saved settings)? [y/N] " RESET
    RESET=${RESET:-N}
    if [[ "$RESET" =~ ^[Yy]([Ee][Ss])?$ ]]; then
        if ! command -v python3 >/dev/null 2>&1; then
            echo "  python3 not found — cannot reset automatically."
            echo "  Open ${ROBLOX_USER_ROOT}/<userId>/InstalledPlugins/0/settings.json"
            echo "  and remove every key starting with \"PixelForge_\"."
        else
            shopt -s nullglob
            FILES=( "$ROBLOX_USER_ROOT"/*/InstalledPlugins/0/settings.json )
            if [[ ${#FILES[@]} -eq 0 ]]; then
                echo "  No plugin settings file found under $ROBLOX_USER_ROOT — nothing to reset."
            else
                for f in "${FILES[@]}"; do
                    n=$(python3 - "$f" <<'PY'
import json, sys
path = sys.argv[1]
with open(path) as fp:
    data = json.load(fp)
keys = [k for k in list(data) if k.startswith("PixelForge_")]
for k in keys:
    del data[k]
if keys:
    with open(path, "w") as fp:
        json.dump(data, fp)
print(len(keys))
PY
                    )
                    echo "  $f: removed $n PixelForge_* key(s)"
                done
            fi
        fi
    fi
fi

echo
echo "Restart Studio (or close + reopen the open place) to pick it up."
