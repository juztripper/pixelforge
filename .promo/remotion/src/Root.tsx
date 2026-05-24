import React from "react";
import { Composition } from "remotion";
import { FPS, HEIGHT, WIDTH } from "./theme";
import { Promo, PROMO_DUR } from "./Promo";

export const RemotionRoot: React.FC = () => {
  return (
    <Composition
      id="Promo"
      component={Promo}
      durationInFrames={PROMO_DUR}
      fps={FPS}
      width={WIDTH}
      height={HEIGHT}
    />
  );
};
