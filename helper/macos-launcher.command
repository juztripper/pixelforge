#!/bin/bash
# PixelForge Uploader launcher for macOS. Double-click this file to start the
# app. (macOS won't run the bare binary on its own: it shows up as a document,
# loses its executable bit on download, and blocks unsigned apps. This script
# fixes all three, then runs it in this Terminal window.)
cd "$(dirname "$0")" || exit 1
BIN="./PixelForgeUploader"
# Clear the "downloaded from the internet" quarantine so the unsigned binary
# can run, and make sure it's executable.
xattr -dr com.apple.quarantine "$BIN" "$0" 2>/dev/null
chmod +x "$BIN" 2>/dev/null
echo "Starting PixelForge Uploader. Keep this window open while you upload."
echo
exec "$BIN"
