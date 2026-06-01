import React from "react";
import {
  AbsoluteFill,
  Sequence,
  interpolate,
  spring,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";
import { C, SEC } from "./theme";
import { display, ui } from "./fonts";
import { Bg } from "./kinetic/Bg";
import { BrandMark } from "./kinetic/BrandMark";
import { FlashWipe } from "./kinetic/FlashWipe";
import { EndCard } from "./kinetic/EndCard";
import { Box, FootageTile, Focus } from "./kinetic/FootageTile";

// v1.6.0 reel, footage-led: open straight on the plugin working so viewers
// instantly get WHAT it is, then the v1.6.0 feature hits, then the end card.
// No text-only intro (it just stalls the value). Footage is the existing
// Studio recordings in public/.

const CENTER: Focus = { scaleFrom: 1.0, scaleTo: 1.05, originX: 50, originY: 46 };
// Big 16:9 stage, centered, with room for a caption beneath.
const STAGE: Box = { left: 200, top: 58, width: 1520, height: 855 };

const Caption: React.FC<{ kicker: string; text: string; delay?: number }> = ({
  kicker,
  text,
  delay = 8,
}) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const p = spring({
    frame: frame - delay,
    fps,
    durationInFrames: 18,
    config: { damping: 16, mass: 0.7, stiffness: 120 },
  });
  return (
    <div style={{ position: "absolute", left: 0, right: 0, bottom: 56, display: "flex", justifyContent: "center" }}>
      <div
        style={{
          opacity: p,
          transform: `translateY(${interpolate(p, [0, 1], [26, 0])}px)`,
          display: "inline-flex",
          alignItems: "center",
          gap: 16,
          padding: "16px 34px",
          borderRadius: 999,
          background: C.bg2,
          border: `1px solid ${C.cardBorder}`,
          boxShadow: `0 16px 40px ${C.shadow1}`,
          fontFamily: ui,
        }}
      >
        <span style={{ fontWeight: 800, fontSize: 26, letterSpacing: 3, textTransform: "uppercase", color: C.accentText }}>
          {kicker}
        </span>
        <span style={{ width: 6, height: 6, borderRadius: 999, background: C.inkDim, opacity: 0.5 }} />
        <span style={{ fontWeight: 800, fontSize: 38, color: C.ink }}>{text}</span>
      </div>
    </div>
  );
};

const FootageBeat: React.FC<{
  src: string;
  trim: number;
  rate: number;
  durationInFrames: number;
  kicker: string;
  text: string;
}> = ({ src, trim, rate, durationInFrames, kicker, text }) => (
  <AbsoluteFill>
    <FootageTile
      src={src}
      trim={trim}
      rate={rate}
      box={STAGE}
      focus={CENTER}
      durationInFrames={durationInFrames}
      accentEdge
      radius={26}
    />
    <Caption kicker={kicker} text={text} delay={10} />
  </AbsoluteFill>
);

// v1.6.0 feature hits.
const Features: React.FC = () => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const pop = (d: number) =>
    spring({ frame: frame - d, fps, durationInFrames: 20, config: { damping: 14, mass: 0.7, stiffness: 130 } });
  const kick = pop(0);
  const items = ["Whole view capture", "Sharper VFX, no halos", "Pinned live preview"];
  return (
    <AbsoluteFill style={{ alignItems: "center", justifyContent: "center", flexDirection: "column", gap: 18 }}>
      <div
        style={{
          opacity: kick,
          fontFamily: ui,
          fontWeight: 800,
          fontSize: 34,
          letterSpacing: 6,
          textTransform: "uppercase",
          color: C.accentText,
          marginBottom: 18,
        }}
      >
        New in v1.6.0
      </div>
      {items.map((t, i) => {
        const p = pop(8 + i * 9);
        return (
          <div
            key={t}
            style={{
              opacity: p,
              transform: `translateX(${interpolate(p, [0, 1], [-44, 0])}px)`,
              display: "flex",
              alignItems: "center",
              gap: 24,
              fontFamily: display,
              fontSize: 86,
              lineHeight: 1.04,
              textTransform: "uppercase",
              color: C.ink,
            }}
          >
            <span style={{ width: 22, height: 22, borderRadius: 6, background: C.accent, boxShadow: `0 0 18px ${C.accent}` }} />
            {t}
          </div>
        );
      })}
    </AbsoluteFill>
  );
};

export const V160_DUR = SEC(12); // 360 frames @ 30fps

export const V160: React.FC = () => {
  return (
    <AbsoluteFill style={{ backgroundColor: C.bg }}>
      <Bg />
      <Sequence durationInFrames={SEC(10)}>
        <BrandMark />
      </Sequence>

      {/* Lead on the real thing: framing + capturing an icon in Studio. */}
      <Sequence from={0} durationInFrames={SEC(4.3)}>
        <FootageBeat
          src="video_principal.mp4"
          trim={Math.round(0.3 * 30)}
          rate={0.55}
          durationInFrames={SEC(4.3)}
          kicker="In Studio"
          text="Any model to a clean transparent icon"
        />
      </Sequence>
      <Sequence from={SEC(4.1)} durationInFrames={12}>
        <FlashWipe colors={[C.magenta, C.green]} durationInFrames={12} spark />
      </Sequence>

      {/* Then where they go: upload + Library. */}
      <Sequence from={SEC(4.3)} durationInFrames={SEC(3.5)}>
        <FootageBeat
          src="video_library.mp4"
          trim={Math.round(0.3 * 30)}
          rate={0.8}
          durationInFrames={SEC(3.5)}
          kicker="Upload + organize"
          text="Straight to Roblox, kept in a Library"
        />
      </Sequence>
      <Sequence from={SEC(7.7)} durationInFrames={10}>
        <FlashWipe colors={[C.accent]} durationInFrames={10} />
      </Sequence>

      <Sequence from={SEC(7.8)} durationInFrames={SEC(2.2)}>
        <Features />
      </Sequence>

      <Sequence from={SEC(10)}>
        <EndCard />
      </Sequence>
    </AbsoluteFill>
  );
};
