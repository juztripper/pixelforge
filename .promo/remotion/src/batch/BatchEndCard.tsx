import React from "react";
import {
  AbsoluteFill,
  Img,
  interpolate,
  spring,
  staticFile,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";
import { ui } from "../fonts";
import { C } from "../theme";
import { P } from "./palette";

const pop = (frame: number, fps: number, delay: number) =>
  spring({
    frame: frame - delay,
    fps,
    durationInFrames: 22,
    config: { damping: 15, mass: 0.7, stiffness: 120 },
  });

// Light end card: icon, an update kicker, the batch line, and the Creator Store
// CTA. Fades in over its first frames so it crossfades from the last footage beat.
export const BatchEndCard: React.FC = () => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const enter = interpolate(frame, [0, 9], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });
  const icon = pop(frame, fps, 4);
  const kick = pop(frame, fps, 12);
  const tag = pop(frame, fps, 18);
  const cta = pop(frame, fps, 26);
  const glow = interpolate(frame, [0, 46], [0.85, 1.08], {
    extrapolateRight: "clamp",
  });

  return (
    <AbsoluteFill
      style={{
        background: `radial-gradient(125% 125% at 50% 26%, ${C.bg2} 0%, ${C.bg} 64%)`,
        alignItems: "center",
        justifyContent: "center",
        opacity: enter,
      }}
    >
      <div
        style={{
          position: "absolute",
          top: "40%",
          width: 1100,
          height: 1100,
          borderRadius: "50%",
          background: `radial-gradient(circle, ${C.accent}28 0%, transparent 60%)`,
          transform: `translateY(-50%) scale(${glow})`,
        }}
      />
      <div
        style={{
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
          gap: 26,
          zIndex: 1,
        }}
      >
        <div
          style={{
            width: 188,
            height: 188,
            borderRadius: 42,
            overflow: "hidden",
            opacity: icon,
            transform: `translateY(${interpolate(icon, [0, 1], [40, 0])}px) scale(${interpolate(icon, [0, 1], [0.8, 1])})`,
            boxShadow: `0 30px 70px ${C.shadow1}, 0 0 60px ${C.accent}33`,
            border: `1px solid ${C.cardBorder}`,
          }}
        >
          <Img
            src={staticFile("plugin_icon.png")}
            style={{ width: 188, height: 188 }}
          />
        </div>

        <div
          style={{
            fontFamily: ui,
            fontWeight: 800,
            fontSize: 30,
            letterSpacing: 3,
            textTransform: "uppercase",
            color: C.accentText,
            opacity: kick,
            transform: `translateY(${interpolate(kick, [0, 1], [14, 0])}px)`,
          }}
        >
          New in v1.5.0
        </div>

        <div
          style={{
            fontFamily: ui,
            fontWeight: 800,
            fontSize: 62,
            color: C.ink,
            letterSpacing: -0.5,
            opacity: tag,
            transform: `translateY(${interpolate(tag, [0, 1], [16, 0])}px)`,
            textAlign: "center",
            maxWidth: 1200,
            lineHeight: 1.05,
          }}
        >
          Batch a whole folder of icons at once
        </div>

        <div
          style={{
            marginTop: 8,
            opacity: cta,
            transform: `scale(${interpolate(cta, [0, 1], [0.9, 1])})`,
            display: "inline-flex",
            alignItems: "center",
            gap: 16,
            padding: "22px 44px",
            borderRadius: 999,
            background: `linear-gradient(90deg, ${P.cta}, ${P.ctaDeep})`,
            color: "#fff",
            fontFamily: ui,
            fontWeight: 800,
            fontSize: 36,
            letterSpacing: 0.3,
            textTransform: "uppercase",
            boxShadow: `0 18px 50px ${P.cta}55`,
          }}
        >
          On the Roblox Creator Store
          <span style={{ transform: "translateY(-2px)" }}>→</span>
        </div>
      </div>
    </AbsoluteFill>
  );
};
