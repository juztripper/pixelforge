import React from "react";
import {
  interpolate,
  OffthreadVideo,
  staticFile,
  useCurrentFrame,
} from "remotion";

// Both recordings are full-desktop captures; each Crop keeps only the Studio
// window (no macOS menu bar, no Dock, no wallpaper) so the footage fills the
// frame the way the launch video did. Windows are static, so one crop per
// source holds. Both crops share the ~1.882 aspect so they fill the same card
// identically. Measured from each source.
export type Crop = {
  src: string;
  srcW: number;
  srcH: number;
  x: number;
  y: number;
  w: number;
  h: number;
};

// main batch run (21 models): capture, review, save/upload, id table
export const BATCH: Crop = {
  src: "video_batch.mp4",
  srcW: 1920,
  srcH: 1080,
  x: 162,
  y: 104,
  w: 1596,
  h: 848,
};

// separate recording used only for the folder-selection beat (Explorer tree)
export const SELECT: Crop = {
  src: "video_select.mp4",
  srcW: 2880,
  srcH: 1800,
  x: 16,
  y: 116,
  w: 2834,
  h: 1506,
};

const CARD_W = 1680;
const CARD_H = 893; // CARD_W / 1.882
export const CARD_LEFT = Math.round((1920 - CARD_W) / 2);
export const CARD_TOP = Math.round((1080 - CARD_H) / 2);

// No added scale/zoom: the recordings already have their own cursor + zoom
// motion, and layering a ken-burns push on top fought it. We only crossfade
// (fade in at the start, out at the end) so beat cuts dissolve instead of snap.
export const FootageCard: React.FC<{
  crop: Crop;
  trimBefore: number;
  rate: number;
  durationInFrames: number;
  fade?: number;
}> = ({ crop, trimBefore, rate, durationInFrames, fade = 9 }) => {
  const frame = useCurrentFrame();
  const scale = CARD_W / crop.w;
  const vidW = Math.round(crop.srcW * scale);
  const vidH = Math.round(crop.srcH * scale);
  const offX = Math.round(-crop.x * scale);
  const offY = Math.round(-crop.y * scale);

  const fadeIn = interpolate(frame, [0, fade], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });
  const fadeOut = interpolate(
    frame,
    [durationInFrames - fade, durationInFrames],
    [1, 0],
    { extrapolateLeft: "clamp", extrapolateRight: "clamp" }
  );
  const opacity = Math.min(fadeIn, fadeOut);

  return (
    <div
      style={{
        position: "absolute",
        left: CARD_LEFT,
        top: CARD_TOP,
        width: CARD_W,
        height: CARD_H,
        borderRadius: 26,
        overflow: "hidden",
        opacity,
        boxShadow: "0 44px 100px rgba(8,6,18,0.5)",
        outline: "1px solid rgba(255,255,255,0.07)",
      }}
    >
      <OffthreadVideo
        src={staticFile(crop.src)}
        trimBefore={trimBefore}
        playbackRate={rate}
        muted
        style={{
          position: "absolute",
          width: vidW,
          height: vidH,
          left: offX,
          top: offY,
          maxWidth: "none",
        }}
      />
    </div>
  );
};
