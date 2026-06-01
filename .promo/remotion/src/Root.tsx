import React from "react";
import { Composition } from "remotion";
import { FPS, HEIGHT, WIDTH } from "./theme";
import { Promo, PROMO_DUR } from "./Promo";
import { BatchPromo, BATCH_DUR } from "./BatchPromo";
import { BatchPoster } from "./BatchPoster";
import { BatchCompare } from "./BatchCompare";
import { V160, V160_DUR } from "./V160";

export const RemotionRoot: React.FC = () => {
  return (
    <>
      <Composition
        id="V160"
        component={V160}
        durationInFrames={V160_DUR}
        fps={FPS}
        width={WIDTH}
        height={HEIGHT}
      />
      <Composition
        id="Promo"
        component={Promo}
        durationInFrames={PROMO_DUR}
        fps={FPS}
        width={WIDTH}
        height={HEIGHT}
      />
      <Composition
        id="BatchPromo"
        component={BatchPromo}
        durationInFrames={BATCH_DUR}
        fps={FPS}
        width={WIDTH}
        height={HEIGHT}
      />
      <Composition
        id="BatchPoster"
        component={BatchPoster}
        durationInFrames={1}
        fps={FPS}
        width={WIDTH}
        height={HEIGHT}
      />
      <Composition
        id="BatchCompare"
        component={BatchCompare}
        durationInFrames={1}
        fps={FPS}
        width={1920}
        height={1080}
      />
    </>
  );
};
