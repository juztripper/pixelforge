import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame } from "remotion";
import { C } from "../theme";

// The capture mechanic turned into edit grammar: skewed colour bars sweep the
// frame. Two bars (magenta then green) = the two-pass capture flash, used as
// the hero transition; a single accent bar for the quicker section cuts.
export const FlashWipe: React.FC<{
  colors?: string[];
  durationInFrames: number;
  spark?: boolean; // a 1-frame white pop at the midpoint
}> = ({ colors = [C.accent], durationInFrames, spark = false }) => {
  const frame = useCurrentFrame();
  const n = colors.length;
  const span = durationInFrames - (n - 1) * 3;

  return (
    <AbsoluteFill style={{ overflow: "hidden", pointerEvents: "none" }}>
      {colors.map((col, i) => {
        const start = i * 3;
        const x = interpolate(
          frame,
          [start, start + span * 0.45, start + span],
          [-160, 0, 160],
          { extrapolateLeft: "clamp", extrapolateRight: "clamp" }
        );
        return (
          <div
            key={i}
            style={{
              position: "absolute",
              top: "-30%",
              left: 0,
              width: "130%",
              height: "160%",
              background: col,
              transform: `translateX(${x}%) skewX(-10deg)`,
              boxShadow: `0 0 80px ${col}`,
            }}
          />
        );
      })}
      {spark && (
        <AbsoluteFill
          style={{
            backgroundColor: "#fff",
            opacity: interpolate(
              frame,
              [durationInFrames / 2 - 1, durationInFrames / 2, durationInFrames / 2 + 1],
              [0, 0.9, 0],
              { extrapolateLeft: "clamp", extrapolateRight: "clamp" }
            ),
          }}
        />
      )}
    </AbsoluteFill>
  );
};
