import React from "react";
import {
  interpolate,
  spring,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";
import { ui } from "../fonts";
import { P } from "./palette";

// One small accent chip used only on the payoff beat to state the scale ("X
// icons, one pass"). Springs in after the grid starts filling, fades out with
// the beat.
export const Callout: React.FC<{
  text: string;
  durationInFrames: number;
  delay?: number;
}> = ({ text, durationInFrames, delay = 26 }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const inn = spring({
    frame: frame - delay,
    fps,
    durationInFrames: 16,
    config: { damping: 14, mass: 0.6, stiffness: 130 },
  });
  const out = interpolate(
    frame,
    [durationInFrames - 12, durationInFrames - 3],
    [1, 0],
    { extrapolateLeft: "clamp", extrapolateRight: "clamp" }
  );
  const opacity = Math.min(inn, out);
  return (
    <div
      style={{
        position: "absolute",
        right: 96,
        bottom: 120,
        opacity,
        transform: `translateY(${interpolate(inn, [0, 1], [14, 0])}px) scale(${interpolate(inn, [0, 1], [0.9, 1])})`,
      }}
    >
      <div
        style={{
          display: "inline-flex",
          alignItems: "center",
          padding: "13px 26px",
          borderRadius: 16,
          background: `linear-gradient(90deg, ${P.cta}, ${P.ctaDeep})`,
          boxShadow: `0 16px 40px ${P.cta}55`,
        }}
      >
        <span
          style={{
            fontFamily: ui,
            fontWeight: 800,
            fontSize: 32,
            color: "#fff",
            letterSpacing: 0.2,
          }}
        >
          {text}
        </span>
      </div>
    </div>
  );
};
