#!/bin/bash
# Builds the PixelForge X promo assets from the raw screen recording.
# Captions/cards are pre-rendered PNGs (render_text.py) composited via overlay,
# because this ffmpeg build has no drawtext. Re-run render_text.py after editing
# any text, then re-run this.
set -euo pipefail

SRC="/Users/ripper/Downloads/plugin_showcase.mp4"
OUTDIR="/Users/ripper/Downloads"
P="/Users/ripper/Documents/pixelforge/.promo/png"

echo ">> Building main captioned video (hook overlay + walkthrough + end card, 1920x1080)"
ffmpeg -y -hide_banner -loglevel error \
  -i "$SRC" \
  -loop 1 -i "$P/hook.png" \
  -loop 1 -i "$P/c1.png" -loop 1 -i "$P/c2.png" -loop 1 -i "$P/c3.png" \
  -loop 1 -i "$P/c4.png" -loop 1 -i "$P/c5.png" -loop 1 -i "$P/c6.png" \
  -loop 1 -i "$P/wm.png" \
  -loop 1 -framerate 30 -t 2.3 -i "$P/endcard.png" \
  -f lavfi -i "anullsrc=r=44100:cl=stereo" \
  -filter_complex "\
[0:v]scale=1920:1080,setsar=1[base];\
[1:v]fade=t=in:st=0.2:d=0.3:alpha=1,fade=t=out:st=2.4:d=0.4:alpha=1[hook];\
[base][hook]overlay=shortest=1:x=(W-w)/2:y=64:enable='between(t,0.2,2.8)'[h];\
[h][2:v]overlay=shortest=1:x=(W-w)/2:y=64:enable='between(t,3.0,5.0)'[o1];\
[o1][3:v]overlay=shortest=1:x=(W-w)/2:y=64:enable='between(t,5.0,11.0)'[o2];\
[o2][4:v]overlay=shortest=1:x=(W-w)/2:y=64:enable='between(t,11.0,16.3)'[o3];\
[o3][5:v]overlay=shortest=1:x=(W-w)/2:y=64:enable='between(t,16.3,19.1)'[o4];\
[o4][6:v]overlay=shortest=1:x=(W-w)/2:y=64:enable='between(t,19.1,21.3)'[o5];\
[o5][7:v]overlay=shortest=1:x=(W-w)/2:y=64:enable='between(t,21.3,26)'[o6];\
[o6][8:v]overlay=shortest=1:x=42:y=H-h-32[main];\
[main]fade=t=in:st=0:d=0.25[mainf];\
[9:v]setsar=1,fade=t=in:st=0:d=0.35,fade=t=out:st=1.95:d=0.35[ee];\
[mainf][ee]concat=n=2:v=1:a=0[v]" \
  -map "[v]" -map 10:a -t 27.5 \
  -c:v libx264 -profile:v high -pix_fmt yuv420p -preset medium \
  -crf 22 -maxrate 8M -bufsize 16M \
  -c:a aac -b:a 128k -movflags +faststart \
  "$OUTDIR/PixelForge_promo_main.mp4"

echo ">> Building square teaser (1080x1080, 6s: capture -> reveal -> upload)"
ffmpeg -y -hide_banner -loglevel error \
  -ss 16.8 -i "$SRC" \
  -loop 1 -i "$P/teaser_top.png" -loop 1 -i "$P/teaser_bot.png" \
  -filter_complex "\
[0:v]scale=1080:-2,pad=1080:1080:0:(1080-ih)/2:color=0x14161F,setsar=1[v0];\
[v0][1:v]overlay=shortest=1:x=(W-w)/2:y=96[v1];\
[v1][2:v]overlay=shortest=1:x=(W-w)/2:y=H-h-96,fade=t=in:st=0:d=0.3[out]" \
  -map "[out]" -t 6 -an \
  -c:v libx264 -profile:v high -pix_fmt yuv420p -preset medium \
  -crf 22 -maxrate 8M -bufsize 16M -movflags +faststart \
  "$OUTDIR/PixelForge_promo_square.mp4"

echo ">> Done:"
ls -lh "$OUTDIR/PixelForge_promo_main.mp4" "$OUTDIR/PixelForge_promo_square.mp4"
