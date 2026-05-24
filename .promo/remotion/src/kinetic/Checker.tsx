import React from "react";

// The transparency checkerboard, PixelForge's core motif (transparent icons).
// Fills its parent; used as a backing accent behind tiles and the end-card icon.
export const Checker: React.FC<{
  size?: number;
  a?: string;
  b?: string;
  style?: React.CSSProperties;
}> = ({ size = 28, a = "#F0F1F4", b = "#DCDEE6", style }) => {
  const h = size / 2;
  return (
    <div
      style={{
        position: "absolute",
        inset: 0,
        backgroundColor: a,
        backgroundImage: `linear-gradient(45deg, ${b} 25%, transparent 25%), linear-gradient(-45deg, ${b} 25%, transparent 25%), linear-gradient(45deg, transparent 75%, ${b} 75%), linear-gradient(-45deg, transparent 75%, ${b} 75%)`,
        backgroundSize: `${size}px ${size}px`,
        backgroundPosition: `0 0, 0 ${h}px, ${h}px -${h}px, -${h}px 0`,
        ...style,
      }}
    />
  );
};
