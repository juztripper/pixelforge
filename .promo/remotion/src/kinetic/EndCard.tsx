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
import { C } from "../theme";
import { display, ui } from "../fonts";
import { Checker } from "./Checker";

const pop = (frame: number, fps: number, delay: number) =>
  spring({
    frame: frame - delay,
    fps,
    durationInFrames: 22,
    config: { damping: 15, mass: 0.7, stiffness: 120 },
  });

export const EndCard: React.FC = () => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  const icon = pop(frame, fps, 2);
  const name = pop(frame, fps, 11);
  const tag = pop(frame, fps, 20);
  const cta = pop(frame, fps, 28);
  const glow = interpolate(frame, [0, 44], [0.85, 1.08], {
    extrapolateRight: "clamp",
  });

  return (
    <AbsoluteFill
      style={{
        background: `radial-gradient(125% 125% at 50% 26%, ${C.bg2} 0%, ${C.bg} 64%)`,
        alignItems: "center",
        justifyContent: "center",
      }}
    >
      <div
        style={{
          position: "absolute",
          top: "32%",
          width: 1100,
          height: 1100,
          borderRadius: "50%",
          background: `radial-gradient(circle, ${C.accent}30 0%, transparent 60%)`,
          transform: `translateY(-50%) scale(${glow})`,
        }}
      />

      <div
        style={{
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
          gap: 30,
          zIndex: 1,
        }}
      >
        <div
          style={{
            position: "relative",
            width: 204,
            height: 204,
            borderRadius: 46,
            overflow: "hidden",
            opacity: icon,
            transform: `translateY(${interpolate(icon, [0, 1], [40, 0])}px) scale(${interpolate(icon, [0, 1], [0.8, 1])})`,
            boxShadow: `0 30px 70px ${C.shadow1}, 0 0 60px ${C.accent}3a`,
            border: `1px solid ${C.cardBorder}`,
          }}
        >
          <Checker size={26} />
          <Img
            src={staticFile("plugin_icon.png")}
            style={{ position: "absolute", inset: 0, width: 204, height: 204 }}
          />
        </div>

        <div style={{ overflow: "hidden", paddingBottom: 14 }}>
          <div
            style={{
              fontFamily: display,
              fontSize: 134,
              lineHeight: 0.9,
              letterSpacing: -1,
              textTransform: "uppercase",
              color: C.ink,
              transform: `translateY(${interpolate(name, [0, 1], [132, 0])}px)`,
            }}
          >
            PixelForge
          </div>
        </div>

        <div
          style={{
            fontFamily: ui,
            fontWeight: 600,
            fontSize: 36,
            letterSpacing: -0.2,
            color: C.inkDim,
            opacity: tag,
            transform: `translateY(${interpolate(tag, [0, 1], [18, 0])}px)`,
            marginTop: -6,
          }}
        >
          Capture, edit and upload icons inside Studio
        </div>

        <div
          style={{
            marginTop: 16,
            opacity: cta,
            transform: `scale(${interpolate(cta, [0, 1], [0.88, 1])})`,
            display: "inline-flex",
            alignItems: "center",
            gap: 16,
            padding: "22px 44px",
            borderRadius: 999,
            background: `linear-gradient(90deg, ${C.accent}, ${C.accentDeep})`,
            color: "#FFFFFF",
            fontFamily: ui,
            fontWeight: 800,
            fontSize: 38,
            letterSpacing: 0.3,
            textTransform: "uppercase",
            boxShadow: `0 18px 50px ${C.accent}55`,
          }}
        >
          On the Roblox Creator Store
          <span style={{ fontSize: 36, transform: "translateY(-2px)" }}>→</span>
        </div>
      </div>
    </AbsoluteFill>
  );
};
