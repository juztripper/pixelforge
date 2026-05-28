import React from "react";
import {
  interpolate,
  spring,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";
import { ui } from "../fonts";
import { P } from "./palette";
import { CARD_TOP } from "./FootageCard";

// One dark pill, top-center, straddling the top edge of the footage. Springs in
// after the beat's crossfade settles and fades out before the next beat, so two
// captions never overlap during the dissolve.
export const CaptionPill: React.FC<{
  text: string;
  durationInFrames: number;
  delay?: number;
}> = ({ text, durationInFrames, delay = 10 }) => {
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
        top: CARD_TOP - 34,
        left: 0,
        width: "100%",
        display: "flex",
        justifyContent: "center",
        opacity,
        transform: `translateY(${interpolate(inn, [0, 1], [16, 0])}px)`,
      }}
    >
      <div
        style={{
          display: "inline-flex",
          alignItems: "center",
          gap: 16,
          padding: "15px 32px",
          borderRadius: 999,
          background: P.pill,
          border: "1px solid rgba(255,255,255,0.10)",
          boxShadow: "0 18px 44px rgba(8,6,18,0.45)",
          transform: `scale(${interpolate(inn, [0, 1], [0.92, 1])})`,
        }}
      >
        <span
          style={{
            width: 14,
            height: 14,
            borderRadius: "50%",
            background: P.dot,
            boxShadow: `0 0 16px ${P.dot}`,
          }}
        />
        <span
          style={{
            fontFamily: ui,
            fontWeight: 700,
            fontSize: 38,
            letterSpacing: -0.3,
            color: "#fff",
          }}
        >
          {text}
        </span>
      </div>
    </div>
  );
};
