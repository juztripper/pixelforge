import React from "react";
import { ui } from "../fonts";
import { P } from "./palette";

// Small persistent brand mark, bottom-left, like the launch video.
export const Wordmark: React.FC = () => (
  <div
    style={{
      position: "absolute",
      left: 64,
      bottom: 44,
      display: "inline-flex",
      alignItems: "center",
      gap: 11,
      opacity: 0.92,
    }}
  >
    <span
      style={{ width: 13, height: 13, borderRadius: "50%", background: P.dot }}
    />
    <span
      style={{
        fontFamily: ui,
        fontWeight: 800,
        fontSize: 30,
        color: "#fff",
        letterSpacing: -0.2,
      }}
    >
      PixelForge
    </span>
  </div>
);
