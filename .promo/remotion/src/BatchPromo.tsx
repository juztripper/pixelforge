import React from "react";
import { AbsoluteFill, Sequence } from "remotion";
import { FPS } from "./theme";
import { GradientBg } from "./batch/GradientBg";
import { FootageCard, BATCH, SELECT, Crop } from "./batch/FootageCard";
import { CaptionPill } from "./batch/CaptionPill";
import { Wordmark } from "./batch/Wordmark";
import { Callout } from "./batch/Callout";
import { BatchEndCard } from "./batch/BatchEndCard";

const f = (s: number) => Math.round(s * FPS); // source seconds -> frames

// Footage-forward edit: the recording is the hero. Each beat is a slice of the
// one capture, trimmed at `src` (source seconds) and sped up with `rate` to cut
// the dead time. Beats overlap by OVERLAP frames so they crossfade rather than
// hard-cut, and no scale is layered on the footage (it has its own motion).
type Beat = {
  capt: string;
  crop: Crop;
  src: number;
  dur: number;
  rate: number;
  callout?: string;
};

const BEATS: Beat[] = [
  // folder selection comes from the separate recording (Explorer tree)
  { capt: "Select a whole folder of models", crop: SELECT, src: 18.7, dur: 114, rate: 1.0 },
  { capt: "Pick a preset, name them your way", crop: BATCH, src: 11.5, dur: 132, rate: 1.15 },
  { capt: "Capture the whole batch at once", crop: BATCH, src: 17.5, dur: 150, rate: 1.1 },
  {
    capt: "Review and keep the best",
    crop: BATCH,
    src: 22.8,
    dur: 186,
    rate: 1.0,
    callout: "21 icons, one pass",
  },
  { capt: "Save them, upload to Roblox, or both", crop: BATCH, src: 34.0, dur: 114, rate: 1.1 },
  { capt: "Get a name-to-id table for your code", crop: BATCH, src: 36.5, dur: 108, rate: 1.0 },
];

const OVERLAP = 9; // crossfade length between beats
const END_DUR = 135;

let from = 0;
const PLACED = BEATS.map((b) => {
  const placed = { ...b, from };
  from += b.dur - OVERLAP;
  return placed;
});
// `from` now points at the last beat's tail (its fade-out window); the end card
// starts here so it crossfades over that tail.
const END_FROM = from;
export const BATCH_DUR = END_FROM + END_DUR;

export const BatchPromo: React.FC = () => (
  <AbsoluteFill style={{ backgroundColor: "#1a1230" }}>
    <GradientBg />

    {PLACED.map((b, i) => (
      <Sequence key={i} from={b.from} durationInFrames={b.dur}>
        <FootageCard
          crop={b.crop}
          trimBefore={f(b.src)}
          rate={b.rate}
          durationInFrames={b.dur}
        />
        <CaptionPill text={b.capt} durationInFrames={b.dur} />
        {b.callout && <Callout text={b.callout} durationInFrames={b.dur} />}
      </Sequence>
    ))}

    <Sequence durationInFrames={END_FROM}>
      <Wordmark />
    </Sequence>

    <Sequence from={END_FROM} durationInFrames={END_DUR}>
      <BatchEndCard />
    </Sequence>
  </AbsoluteFill>
);
