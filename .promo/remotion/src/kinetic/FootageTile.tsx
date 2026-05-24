import React from "react";
import {
  interpolate,
  OffthreadVideo,
  spring,
  staticFile,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";
import { C } from "../theme";

export type Box = { left: number; top: number; width: number; height: number };
export type Focus = {
  scaleFrom: number;
  scaleTo: number;
  originX: number;
  originY: number;
};

// A slice of footage that punches in as a rounded card, drifts with a slow Ken
// Burns push, then snaps away. `rate` < 1 slows the recording so a beat can
// linger on a small action (a slider drag, the background toggle) without
// running into the next moment of the source.
export const FootageTile: React.FC<{
  src: string;
  trim: number;
  box: Box;
  focus: Focus;
  durationInFrames: number;
  rotate?: number;
  delay?: number;
  rate?: number;
  accentEdge?: boolean;
  radius?: number;
}> = ({
  src,
  trim,
  box,
  focus,
  durationInFrames,
  rotate = 0,
  delay = 0,
  rate = 1,
  accentEdge = false,
  radius = 24,
}) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  const inn = spring({
    frame: frame - delay,
    fps,
    durationInFrames: 20,
    config: { damping: 15, mass: 0.7, stiffness: 120 },
  });
  const scaleIn = interpolate(inn, [0, 1], [0.84, 1]);
  const ty = interpolate(inn, [0, 1], [70, 0]);

  const out = interpolate(
    frame,
    [durationInFrames - 10, durationInFrames],
    [0, 1],
    { extrapolateLeft: "clamp", extrapolateRight: "clamp" }
  );
  const opacity = Math.min(
    interpolate(frame - delay, [0, 6], [0, 1], {
      extrapolateLeft: "clamp",
      extrapolateRight: "clamp",
    }),
    1 - out
  );
  const exitScale = interpolate(out, [0, 1], [1, 0.93]);

  const kb = interpolate(frame, [0, durationInFrames], [
    focus.scaleFrom,
    focus.scaleTo,
  ]);

  return (
    <div
      style={{
        position: "absolute",
        left: box.left,
        top: box.top,
        width: box.width,
        height: box.height,
        opacity,
        transform: `translateY(${ty + out * -26}px) scale(${scaleIn * exitScale}) rotate(${rotate}deg)`,
        borderRadius: radius,
        overflow: "hidden",
        background: "#fff",
        border: accentEdge
          ? `3px solid ${C.accent}`
          : `1px solid ${C.cardBorder}`,
        boxShadow: accentEdge
          ? `0 34px 80px ${C.shadow1}, 0 4px 14px ${C.shadow2}, 0 0 60px ${C.accent}44`
          : `0 34px 80px ${C.shadow1}, 0 4px 14px ${C.shadow2}`,
      }}
    >
      <div
        style={{
          position: "absolute",
          inset: 0,
          transform: `scale(${kb})`,
          transformOrigin: `${focus.originX}% ${focus.originY}%`,
        }}
      >
        <OffthreadVideo
          src={staticFile(src)}
          trimBefore={trim}
          playbackRate={rate}
          muted
          style={{ width: "100%", height: "100%", objectFit: "cover" }}
        />
      </div>
    </div>
  );
};
