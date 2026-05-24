import React from "react";
import {
  AbsoluteFill,
  interpolate,
  Sequence,
  spring,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";
import { C, FPS } from "./theme";
import { ui } from "./fonts";
import { Bg } from "./kinetic/Bg";
import { Checker } from "./kinetic/Checker";
import { BrandMark } from "./kinetic/BrandMark";
import { FlashWipe } from "./kinetic/FlashWipe";
import { EndCard } from "./kinetic/EndCard";
import { Kinetic, Line } from "./kinetic/Kinetic";
import { Box, FootageTile, Focus } from "./kinetic/FootageTile";

const f = (s: number) => Math.round(s * FPS); // source seconds -> frames
const P = "video_principal.mp4";
const L = "video_library.mp4";

// The recordings are full 16:9 Studio captures (1728x972). Every footage card
// keeps that aspect and barely zooms, so the whole interface stays visible and
// undistorted, the way it was recorded. Layout boxes below are all 16:9.
const CENTER: Focus = { scaleFrom: 1.0, scaleTo: 1.03, originX: 50, originY: 50 };

// standard side card (16:9) and its left/right placements
const CARD_W = 1040;
const CARD_H = 585;
const CARD_TOP = 248; // vertically centered in 1080
const cardRight: Box = { left: 808, top: CARD_TOP, width: CARD_W, height: CARD_H };
const cardLeft: Box = { left: 72, top: CARD_TOP, width: CARD_W, height: CARD_H };

type Tile = {
  src: string;
  trim: number;
  box: Box;
  rate?: number;
  delay?: number;
  accentEdge?: boolean;
};

type Beat = {
  key: string;
  dur: number;
  hero?: boolean; // magenta->green wipe leads INTO this beat
  head: {
    lines: Line[];
    size: number;
    align?: "left" | "center" | "right";
    kicker?: string;
    marker?: boolean;
    delay?: number;
    style: React.CSSProperties;
  };
  tiles?: Tile[];
  checker?: Box;
  sub?: { text: string; style: React.CSSProperties };
};

const OVERLAP = 8;

// word + tile beats. Word side alternates L/R; CAPTURE is the hero break with a
// dominant 16:9 card and its word on white beneath it.
const BEATS: Beat[] = [
  {
    key: "frame",
    dur: 115,
    head: {
      kicker: "Frame it",
      lines: [{ text: "Point at" }, { text: "any model", accent: true }],
      size: 100,
      align: "left",
      marker: true,
      style: { left: 72, top: 330, width: 700 },
    },
    sub: {
      text: "orbit · zoom · FOV · center",
      style: { left: 72, top: 624, width: 700, textAlign: "left" },
    },
    tiles: [{ src: P, trim: f(0.3), box: cardRight, rate: 0.5 }],
  },
  {
    key: "capture",
    dur: 138,
    head: {
      kicker: "Transparent or solid",
      lines: [{ text: "Capture." }],
      size: 132,
      align: "left",
      style: { left: 110, top: 828 },
    },
    tiles: [
      {
        src: P,
        trim: f(2.7),
        box: { left: 320, top: 80, width: 1280, height: 720 },
        rate: 0.7,
        accentEdge: true,
      },
    ],
  },
  {
    key: "transparent",
    dur: 128,
    hero: true,
    head: {
      kicker: "The result",
      lines: [
        { text: "Clean." },
        { text: "Transparent.", accent: true },
        { text: "No fringe." },
      ],
      size: 88,
      align: "left",
      marker: true,
      style: { left: 72, top: 300, width: 700 },
    },
    checker: { left: 880, top: 200, width: 940, height: 680 },
    tiles: [
      {
        src: P,
        trim: f(5.1),
        box: { left: 900, top: 287, width: 900, height: 506 },
        delay: 5,
      },
    ],
  },
  {
    key: "recolor",
    dur: 115,
    head: {
      kicker: "Recolor",
      lines: [{ text: "Shift the" }, { text: "colors", accent: true }],
      size: 100,
      align: "right",
      marker: true,
      style: { left: 1148, top: 340, width: 700 },
    },
    sub: {
      text: "hue · saturation",
      style: { left: 1148, top: 624, width: 700, textAlign: "right" },
    },
    tiles: [{ src: P, trim: f(11.5), box: cardLeft }],
  },
  {
    key: "tone",
    dur: 110,
    head: {
      kicker: "Fine-tune",
      lines: [{ text: "Dial in" }, { text: "the look", accent: true }],
      size: 100,
      align: "left",
      style: { left: 72, top: 344, width: 700 },
    },
    sub: {
      text: "brightness · contrast",
      style: { left: 72, top: 600, width: 700, textAlign: "left" },
    },
    tiles: [{ src: P, trim: f(15.5), box: cardRight }],
  },
  {
    key: "outline",
    dur: 115,
    head: {
      kicker: "Outline",
      lines: [{ text: "Add a clean" }, { text: "outline", accent: true }],
      size: 94,
      align: "right",
      marker: true,
      style: { left: 1148, top: 340, width: 700 },
    },
    sub: {
      text: "width · color · opacity",
      style: { left: 1148, top: 600, width: 700, textAlign: "right" },
    },
    tiles: [{ src: P, trim: f(22.5), box: cardLeft }],
  },
  {
    key: "upload",
    dur: 115,
    head: {
      kicker: "Upload",
      lines: [{ text: "Send it" }, { text: "to Roblox", accent: true }],
      size: 102,
      align: "left",
      marker: true,
      style: { left: 72, top: 344, width: 700 },
    },
    sub: {
      text: "straight from Studio",
      style: { left: 72, top: 604, width: 700, textAlign: "left" },
    },
    tiles: [{ src: P, trim: f(29.8), box: cardRight }],
  },
  {
    key: "library",
    dur: 120,
    head: {
      kicker: "Library",
      lines: [{ text: "Every icon," }, { text: "one place", accent: true }],
      size: 94,
      align: "right",
      marker: true,
      style: { left: 1148, top: 344, width: 700 },
    },
    sub: {
      text: "copy id · rename",
      style: { left: 1148, top: 604, width: 700, textAlign: "right" },
    },
    tiles: [{ src: L, trim: f(4.5), box: cardLeft }],
  },
  {
    key: "organize",
    dur: 125,
    head: {
      kicker: "Stay organized",
      lines: [{ text: "Sort into" }, { text: "folders", accent: true }],
      size: 100,
      align: "left",
      style: { left: 72, top: 344, width: 700 },
    },
    sub: {
      text: "drag to sort",
      style: { left: 72, top: 600, width: 700, textAlign: "left" },
    },
    tiles: [{ src: L, trim: f(9.8), box: cardRight }],
  },
];

const TITLE_DUR = 105;
const END_DUR = 135;

let cursor = TITLE_DUR - OVERLAP;
const PLACED = BEATS.map((b) => {
  const from = cursor;
  cursor += b.dur - OVERLAP;
  return { ...b, from };
});
const END_FROM = cursor;
export const PROMO_DUR = END_FROM + END_DUR;

// transitions: accent bar on each cut, magenta->green into the hero beats
const WIPES: { at: number; dur: number; colors: string[]; spark?: boolean }[] = [
  { at: TITLE_DUR, dur: 12, colors: [C.accent] },
  ...PLACED.slice(1).map((b) =>
    b.hero
      ? { at: b.from, dur: 18, colors: [C.magenta, C.green], spark: true }
      : { at: b.from, dur: 12, colors: [C.accent] }
  ),
  { at: END_FROM, dur: 18, colors: [C.magenta, C.green], spark: true },
];

const Sub: React.FC<{ text: string; style: React.CSSProperties }> = ({
  text,
  style,
}) => {
  const frame = useCurrentFrame();
  const op = interpolate(frame, [14, 28], [0, 1], {
    extrapolateLeft: "clamp",
    extrapolateRight: "clamp",
  });
  return (
    <div
      style={{
        position: "absolute",
        fontFamily: ui,
        fontWeight: 600,
        fontSize: 31,
        letterSpacing: 1,
        textTransform: "uppercase",
        color: C.inkDim,
        opacity: op,
        transform: `translateY(${interpolate(op, [0, 1], [12, 0])}px)`,
        ...style,
      }}
    >
      {text}
    </div>
  );
};

const Title: React.FC<{ durationInFrames: number }> = ({ durationInFrames }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const chip = spring({
    frame,
    fps,
    durationInFrames: 24,
    config: { damping: 12, mass: 0.6, stiffness: 140 },
  });
  return (
    <AbsoluteFill style={{ alignItems: "center", justifyContent: "center" }}>
      <div
        style={{
          position: "absolute",
          top: 244,
          width: 108,
          height: 108,
          borderRadius: 26,
          overflow: "hidden",
          border: `3px solid ${C.accent}`,
          boxShadow: `0 18px 50px ${C.shadow1}, 0 0 50px ${C.accent}55`,
          transform: `scale(${interpolate(chip, [0, 1], [0.4, 1])}) rotate(${interpolate(chip, [0, 1], [-25, 0])}deg)`,
          opacity: chip,
        }}
      >
        <Checker size={20} />
      </div>
      <Kinetic
        kicker="For Roblox Studio"
        lines={[{ text: "Game icons" }, { text: "in seconds", accent: true }]}
        size={158}
        align="center"
        marker
        delay={10}
        durationInFrames={durationInFrames}
        style={{ left: 0, width: "100%", top: 404, alignItems: "center" }}
      />
    </AbsoluteFill>
  );
};

export const Promo: React.FC = () => {
  return (
    <AbsoluteFill style={{ backgroundColor: "#fff" }}>
      <Bg />

      <Sequence durationInFrames={TITLE_DUR + 2}>
        <Title durationInFrames={TITLE_DUR + 2} />
      </Sequence>

      {PLACED.map((b) => (
        <Sequence key={b.key} from={b.from} durationInFrames={b.dur}>
          {b.checker && (
            <div
              style={{
                position: "absolute",
                left: b.checker.left,
                top: b.checker.top,
                width: b.checker.width,
                height: b.checker.height,
                borderRadius: 28,
                overflow: "hidden",
                border: `1px solid ${C.cardBorder}`,
                boxShadow: `0 34px 80px ${C.shadow1}`,
              }}
            >
              <Checker size={30} />
            </div>
          )}
          {b.tiles?.map((t, i) => (
            <FootageTile
              key={i}
              src={t.src}
              trim={t.trim}
              box={t.box}
              focus={CENTER}
              rate={t.rate}
              delay={t.delay}
              accentEdge={t.accentEdge}
              durationInFrames={b.dur}
            />
          ))}
          <Kinetic
            lines={b.head.lines}
            size={b.head.size}
            align={b.head.align}
            kicker={b.head.kicker}
            marker={b.head.marker}
            delay={b.head.delay}
            durationInFrames={b.dur}
            style={{ ...b.head.style }}
          />
          {b.sub && <Sub text={b.sub.text} style={b.sub.style} />}
        </Sequence>
      ))}

      <Sequence durationInFrames={END_FROM}>
        <BrandMark />
      </Sequence>

      {WIPES.map((w, i) => (
        <Sequence
          key={i}
          from={w.at - Math.round(w.dur * 0.45)}
          durationInFrames={w.dur}
        >
          <FlashWipe colors={w.colors} durationInFrames={w.dur} spark={w.spark} />
        </Sequence>
      ))}

      <Sequence from={END_FROM} durationInFrames={END_DUR}>
        <EndCard />
      </Sequence>
    </AbsoluteFill>
  );
};
