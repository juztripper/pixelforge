#!/bin/bash
# Packages the macOS builds as double-clickable zips: each contains the binary
# (named PixelForgeUploader) plus a "Start PixelForge Uploader.command"
# launcher. The zip preserves the executable bit so the .command runs on
# double-click after extraction. Run `npm run build` (and build-mac-x64) first.
set -e
cd "$(dirname "$0")"

make_zip() {
	local arch="$1" bin="dist/$2"
	[ -f "$bin" ] || { echo "skip $arch ($bin not built)"; return; }
	local stage="dist/stage-$arch"
	rm -rf "$stage"; mkdir -p "$stage"
	cp "$bin" "$stage/PixelForgeUploader"
	cp macos-launcher.command "$stage/Start PixelForge Uploader.command"
	chmod +x "$stage/PixelForgeUploader" "$stage/Start PixelForge Uploader.command"
	(cd "$stage" && zip -q -X "../PixelForgeUploader-macOS-$arch.zip" "PixelForgeUploader" "Start PixelForge Uploader.command")
	rm -rf "$stage"
	echo "dist/PixelForgeUploader-macOS-$arch.zip"
}

make_zip arm64 PixelForgeUploader-macos-arm64
make_zip x64 PixelForgeUploader-macos-x64
