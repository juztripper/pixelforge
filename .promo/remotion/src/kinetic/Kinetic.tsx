import React from "react";
import { interpolate, spring, useCurrentFrame, useVideoConfig } from "remotion";
import { C } from "../theme";
import { display, ui } from "../fonts";

export type Line = { text: string; accent?: boolean };

// Big poster headline that reveals word-by-word from a clipping mask, holds
// with a gentle float, then slides out as a block. The workhorse of the
// type-driven edit.
export const Kinetic: React.FC<{
  lines: Line[];
  size: number;
  durationInFrames: number;
  align?: "left" | "center" | "right";
  kicker?: string;
  marker?: boolean;
  delay?: number;
  style?: React.CSSProperties;
}> = ({
  lines,
  size,
  durationInFrames,
  align = "left",
  kicker,
  marker,
  delay = 0,
  style,
}) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();

  const items =
    align === "center" ? "center" : align === "right" ? "flex-end" : "flex-start";
  const justify =
    align === "center" ? "center" : align === "right" ? "flex-end" : "flex-start";

  let wi = 0;
  const exit = interpolate(
    frame,
    [durationInFrames - 9, durationInFrames],
    [0, 1],
    { extrapolateLeft: "clamp", extrapolateRight: "clamp" }
  );
  const exitY = exit * -size * 1.15;
  // gentle float so long holds stay alive
  const floatY = Math.sin((frame - delay) / 42) * 3;

  const kickIn = interpolate(frame - delay, [0, 9], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });
  const markerIn = spring({
    frame: frame - delay - 12,
    fps,
    durationInFrames: 16,
    config: { damping: 16, mass: 0.6 },
  });

  return (
    <div
      style={{
        position: "absolute",
        display: "flex",
        flexDirection: "column",
        alignItems: items,
        gap: 4,
        transform: `translateY(${exitY + floatY}px)`,
        opacity: 1 - exit,
        ...style,
      }}
    >
      {kicker && (
        <div
          style={{
            fontFamily: ui,
            fontWeight: 700,
            fontSize: Math.max(17, size * 0.13),
            letterSpacing: 6,
            textTransform: "uppercase",
            color: C.accentText,
            opacity: kickIn,
            transform: `translateY(${interpolate(kickIn, [0, 1], [12, 0])}px)`,
            marginBottom: size * 0.08,
            display: "flex",
            alignItems: "center",
            gap: 12,
          }}
        >
          <span
            style={{
              width: Math.max(22, size * 0.16),
              height: 4,
              background: C.accent,
              borderRadius: 2,
            }}
          />
          {kicker}
        </div>
      )}

      {lines.map((line, li) => (
        <div
          key={li}
          style={{
            overflow: "hidden",
            paddingBottom: size * 0.06,
            display: "flex",
            flexWrap: "wrap",
            justifyContent: justify,
            gap: `0 ${size * 0.24}px`,
          }}
        >
          {line.text.split(" ").map((word, k) => {
            const idx = wi++;
            const r = spring({
              frame: frame - delay - idx * 4,
              fps,
              durationInFrames: 18,
              config: { damping: 15, mass: 0.6, stiffness: 110 },
            });
            const y = interpolate(r, [0, 1], [size * 1.05, 0]);
            return (
              <span
                key={k}
                style={{
                  display: "inline-block",
                  transform: `translateY(${y}px)`,
                  fontFamily: display,
                  fontSize: size,
                  lineHeight: 0.94,
                  letterSpacing: -0.5,
                  textTransform: "uppercase",
                  color: line.accent ? C.accentText : C.ink,
                  textShadow: "0 2px 12px rgba(20,24,40,0.10)",
                }}
              >
                {word}
              </span>
            );
          })}
        </div>
      ))}

      {marker && (
        <div
          style={{
            marginTop: size * 0.12,
            height: 8,
            width: size * 3.2,
            borderRadius: 4,
            background: `linear-gradient(90deg, ${C.accent}, ${C.accentDeep})`,
            transform: `scaleX(${markerIn})`,
            transformOrigin: align === "right" ? "right" : "left",
          }}
        />
      )}
    </div>
  );
};
