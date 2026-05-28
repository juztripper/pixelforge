import React from "react";
import { AbsoluteFill, useCurrentFrame } from "remotion";
import { P } from "./palette";

// Vibrant backdrop that frames the footage card. Drifts very slowly so it feels
// alive without pulling attention off the recording.
export const GradientBg: React.FC = () => {
  const frame = useCurrentFrame();
  const d = Math.sin(frame / 95) * 3.5;
  return (
    <AbsoluteFill
      style={{
        background: `
          radial-gradient(72% 90% at ${14 + d}% 10%, ${P.gOrange} 0%, transparent 46%),
          radial-gradient(75% 92% at ${88 - d}% 20%, ${P.gMagenta} 0%, transparent 50%),
          radial-gradient(95% 95% at 58% 110%, ${P.gTeal} 0%, transparent 56%),
          linear-gradient(135deg, ${P.gDeep} 0%, #1a1230 100%)`,
      }}
    />
  );
};
