import React from "react";
import { AbsoluteFill, Img, staticFile } from "remotion";
import { GradientBg } from "./batch/GradientBg";
import { ui } from "./fonts";
import { P } from "./batch/palette";

// Static poster for the quote-tweet: the real review-grid screenshot framed on
// the brand gradient with one headline + a proof callout. Lightly branded so it
// catches the eye without reading as an ad. All elements are static (no springs)
// so a still at any frame is complete.
const CARD_W = 1506;
const CARD_H = 800;
const CARD_LEFT = Math.round((1920 - CARD_W) / 2);
const CARD_TOP = 232;

export const BatchPoster: React.FC = () => (
  <AbsoluteFill>
    <GradientBg />

    {/* headline band */}
    <div
      style={{
        position: "absolute",
        top: 66,
        left: 0,
        width: "100%",
        display: "flex",
        flexDirection: "column",
        alignItems: "center",
        gap: 12,
      }}
    >
      <div
        style={{
          fontFamily: ui,
          fontWeight: 800,
          fontSize: 26,
          letterSpacing: 4,
          textTransform: "uppercase",
          color: "#fff",
          opacity: 0.92,
          textShadow: "0 2px 14px rgba(0,0,0,0.4)",
        }}
      >
        New in v1.5.0
      </div>
      <div
        style={{
          fontFamily: ui,
          fontWeight: 800,
          fontSize: 64,
          letterSpacing: -0.5,
          color: "#fff",
          textShadow: "0 4px 24px rgba(0,0,0,0.45)",
        }}
      >
        Batch a whole folder of icons at once
      </div>
    </div>

    {/* screenshot card */}
    <div
      style={{
        position: "absolute",
        left: CARD_LEFT,
        top: CARD_TOP,
        width: CARD_W,
        height: CARD_H,
        borderRadius: 24,
        overflow: "hidden",
        boxShadow: "0 44px 100px rgba(8,6,18,0.55)",
        outline: "1px solid rgba(255,255,255,0.08)",
      }}
    >
      <Img
        src={staticFile("batch_grid.png")}
        style={{ width: CARD_W, height: CARD_H }}
      />
    </div>

    {/* proof callout, bottom-right over the card */}
    <div
      style={{
        position: "absolute",
        right: CARD_LEFT + 28,
        top: CARD_TOP + CARD_H - 86,
        display: "inline-flex",
        alignItems: "center",
        padding: "15px 30px",
        borderRadius: 16,
        background: `linear-gradient(90deg, ${P.cta}, ${P.ctaDeep})`,
        boxShadow: `0 16px 40px ${P.cta}66`,
      }}
    >
      <span
        style={{
          fontFamily: ui,
          fontWeight: 800,
          fontSize: 34,
          color: "#fff",
          letterSpacing: 0.2,
        }}
      >
        21 models → 21 icons
      </span>
    </div>

    {/* wordmark, bottom-left */}
    <div
      style={{
        position: "absolute",
        left: 64,
        bottom: 44,
        display: "inline-flex",
        alignItems: "center",
        gap: 12,
      }}
    >
      <span
        style={{ width: 16, height: 16, borderRadius: "50%", background: P.dot }}
      />
      <span
        style={{
          fontFamily: ui,
          fontWeight: 800,
          fontSize: 34,
          color: "#fff",
          letterSpacing: -0.2,
          textShadow: "0 2px 12px rgba(0,0,0,0.35)",
        }}
      >
        PixelForge
      </span>
    </div>
  </AbsoluteFill>
);
