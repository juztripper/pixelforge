import React from "react";
import { interpolate, useCurrentFrame } from "remotion";
import { C } from "../theme";
import { ui } from "../fonts";

// Persistent capture-tool chrome, top-left: a pulsing record dot + wordmark.
// Sells "this is a live tool" without stealing focus from the type.
export const BrandMark: React.FC = () => {
  const frame = useCurrentFrame();
  const op = interpolate(frame, [6, 20], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });
  const pulse = 0.55 + 0.45 * (0.5 + 0.5 * Math.sin(frame / 7));

  return (
    <div
      style={{
        position: "absolute",
        top: 52,
        left: 64,
        display: "flex",
        alignItems: "center",
        gap: 12,
        opacity: op,
        fontFamily: ui,
      }}
    >
      <span
        style={{
          width: 13,
          height: 13,
          borderRadius: 999,
          background: C.accent,
          opacity: pulse,
          boxShadow: `0 0 14px ${C.accent}`,
        }}
      />
      <span
        style={{
          fontWeight: 800,
          fontSize: 24,
          letterSpacing: 3,
          textTransform: "uppercase",
          color: C.ink,
        }}
      >
        PixelForge
      </span>
    </div>
  );
};
