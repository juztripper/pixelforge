import React from "react";
import { AbsoluteFill, interpolate, useCurrentFrame } from "remotion";
import { C } from "../theme";

// Living light background: soft warm-white gradient, a drifting accent glow, a
// slow parallax dot grid and a faint vignette. One continuous layer behind
// every hard cut so the edit reads as energetic content swaps, not blank gaps.
export const Bg: React.FC = () => {
  const frame = useCurrentFrame();

  const gx = Math.sin(frame / 90) * 14;
  const gy = Math.cos(frame / 70) * 10;
  const gScale = 1 + Math.sin(frame / 120) * 0.08;
  const gridShift = (frame * 0.3) % 48;

  return (
    <AbsoluteFill style={{ backgroundColor: C.bg, overflow: "hidden" }}>
      <AbsoluteFill
        style={{
          background: `radial-gradient(125% 125% at 50% -12%, ${C.bg2} 0%, ${C.bg} 58%)`,
        }}
      />
      <AbsoluteFill
        style={{
          backgroundImage: `radial-gradient(${C.line} 1.4px, transparent 1.6px)`,
          backgroundSize: "48px 48px",
          backgroundPosition: `${-gridShift}px ${-gridShift}px`,
          opacity: 0.7,
          maskImage:
            "radial-gradient(130% 100% at 50% 42%, black 30%, transparent 78%)",
          WebkitMaskImage:
            "radial-gradient(130% 100% at 50% 42%, black 30%, transparent 78%)",
        }}
      />
      <div
        style={{
          position: "absolute",
          left: `${50 + gx}%`,
          top: `${26 + gy}%`,
          width: 1300,
          height: 1300,
          transform: `translate(-50%, -50%) scale(${gScale})`,
          background: `radial-gradient(circle, ${C.accent}26 0%, ${C.accent}12 34%, transparent 62%)`,
          filter: "blur(8px)",
        }}
      />
      <AbsoluteFill
        style={{
          background:
            "radial-gradient(145% 125% at 50% 50%, transparent 58%, rgba(20,24,40,0.07) 100%)",
        }}
      />
      {/* opening fade up from white */}
      <AbsoluteFill
        style={{
          backgroundColor: "#fff",
          opacity: interpolate(frame, [0, 10], [1, 0], {
            extrapolateLeft: "clamp",
            extrapolateRight: "clamp",
          }),
        }}
      />
    </AbsoluteFill>
  );
};
