import React from "react";
import { AbsoluteFill, Img, staticFile } from "remotion";
import { ui } from "./fonts";
import { C } from "./theme";

// Static 16:9 comparison poster. Honest, verified feature matrix vs the two
// famous competitors. Rows kept tight: shared essentials (so competitors get
// their checks) plus the workflow features where PixelForge pulls ahead.
// Competitor cells reflect each plugin's public Creator Store listing.

const LABEL_X = 90;
const PF = 910;
const PB = 1290;
const MP = 1670;

type Row = { label: string; pf: boolean; pb: boolean; mp: boolean };
const ROWS: Row[] = [
  { label: "Clean transparent PNG", pf: true, pb: true, mp: true },
  { label: "Upload to Roblox in one click", pf: true, pb: false, mp: true },
  { label: "Batch many models at once", pf: true, pb: false, mp: true },
  { label: "Recolor + adjust (hue, saturation, contrast)", pf: true, pb: false, mp: false },
  { label: "Reusable presets (camera + look)", pf: true, pb: false, mp: false },
  { label: "Built-in icon library + folders", pf: true, pb: false, mp: false },
];

const ROW_TOP = 400;
const ROW_H = 84;
const RECT_TOP = 168;
const GREEN = "#23B24A";
const OFF = "#C3C7D2";

const Mark: React.FC<{ on: boolean }> = ({ on }) =>
  on ? (
    <div
      style={{
        width: 50,
        height: 50,
        borderRadius: "50%",
        background: GREEN,
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        boxShadow: `0 6px 16px ${GREEN}40`,
      }}
    >
      <span style={{ color: "#fff", fontSize: 30, fontWeight: 900 }}>✓</span>
    </div>
  ) : (
    <div style={{ fontSize: 42, color: OFF, fontWeight: 800, lineHeight: 1 }}>–</div>
  );

const IconHead: React.FC<{
  cx: number;
  file: string;
  fill: boolean;
  name: string;
  sub: string;
  highlight?: boolean;
}> = ({ cx, file, fill, name, sub, highlight }) => (
  <div
    style={{
      position: "absolute",
      left: cx - 185,
      top: 178,
      width: 370,
      display: "flex",
      flexDirection: "column",
      alignItems: "center",
      gap: 12,
    }}
  >
    <div
      style={{
        width: 116,
        height: 116,
        borderRadius: 26,
        background: "#fff",
        border: `1px solid ${C.cardBorder}`,
        boxShadow: highlight ? `0 14px 36px ${C.accent}40` : `0 10px 26px ${C.shadow1}`,
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        overflow: "hidden",
      }}
    >
      <Img
        src={staticFile(file)}
        style={fill ? { width: 116, height: 116 } : { width: 92, height: 92 }}
      />
    </div>
    <div
      style={{
        fontFamily: ui,
        fontWeight: 800,
        fontSize: 30,
        color: highlight ? C.accentText : C.ink,
        display: "flex",
        alignItems: "center",
        gap: 8,
        whiteSpace: "nowrap",
      }}
    >
      {highlight && <span style={{ fontSize: 23 }}>★</span>}
      {name}
    </div>
    <div style={{ fontFamily: ui, fontWeight: 600, fontSize: 19, color: C.inkDim }}>
      {sub}
    </div>
  </div>
);

export const BatchCompare: React.FC = () => (
  <AbsoluteFill
    style={{
      background: `radial-gradient(120% 95% at 50% 0%, ${C.bg2} 0%, ${C.bg} 72%)`,
    }}
  >
    {/* title */}
    <div style={{ position: "absolute", top: 46, left: 0, width: "100%", textAlign: "center" }}>
      <div style={{ fontFamily: ui, fontWeight: 800, fontSize: 54, color: C.ink, letterSpacing: -0.5 }}>
        How PixelForge compares
      </div>
      <div style={{ fontFamily: ui, fontWeight: 600, fontSize: 25, color: C.inkDim, marginTop: 11 }}>
        The most popular Roblox icon plugins, side by side
      </div>
    </div>

    {/* highlighted PixelForge column */}
    <div
      style={{
        position: "absolute",
        left: PF - 158,
        top: RECT_TOP,
        width: 316,
        height: ROW_TOP + ROWS.length * ROW_H - RECT_TOP + 12,
        borderRadius: 26,
        background: `${C.accent}12`,
        border: `2px solid ${C.accent}`,
        boxShadow: `0 20px 54px ${C.accent}2e`,
      }}
    />

    {/* column heads */}
    <IconHead cx={PF} file="pf_icon_noborder.png" fill name="PixelForge" sub="$4.99" highlight />
    <IconHead cx={PB} file="cmp_photobooth.png" fill={false} name="Photobooth" sub="EgoMoose · $4.99" />
    <IconHead cx={MP} file="cmp_model.png" fill={false} name="Model Photobooth" sub="Chahier · $4.99" />

    {/* rows */}
    {ROWS.map((r, i) => {
      const y = ROW_TOP + i * ROW_H;
      return (
        <div key={i} style={{ position: "absolute", left: 0, top: y, width: "100%", height: ROW_H }}>
          {i % 2 === 0 && (
            <div
              style={{
                position: "absolute",
                left: 56,
                right: 56,
                top: 0,
                height: ROW_H,
                borderRadius: 16,
                background: "rgba(20,24,40,0.035)",
              }}
            />
          )}
          <div
            style={{
              position: "absolute",
              left: LABEL_X,
              top: 0,
              height: ROW_H,
              width: 640,
              display: "flex",
              alignItems: "center",
              fontFamily: ui,
              fontWeight: 600,
              fontSize: 29,
              color: C.ink,
            }}
          >
            {r.label}
          </div>
          {[
            { cx: PF, on: r.pf },
            { cx: PB, on: r.pb },
            { cx: MP, on: r.mp },
          ].map((c, j) => (
            <div
              key={j}
              style={{
                position: "absolute",
                left: c.cx - 28,
                top: ROW_H / 2 - 25,
                width: 56,
                display: "flex",
                justifyContent: "center",
              }}
            >
              <Mark on={c.on} />
            </div>
          ))}
        </div>
      );
    })}

    {/* CTA */}
    <div style={{ position: "absolute", top: 936, left: 0, width: "100%", display: "flex", justifyContent: "center" }}>
      <div
        style={{
          display: "inline-flex",
          alignItems: "center",
          gap: 14,
          padding: "17px 40px",
          borderRadius: 999,
          background: `linear-gradient(90deg, ${C.accent}, ${C.accentDeep})`,
          color: "#fff",
          fontFamily: ui,
          fontWeight: 800,
          fontSize: 30,
          letterSpacing: 0.3,
          boxShadow: `0 14px 40px ${C.accent}55`,
        }}
      >
        Get PixelForge on the Creator Store
        <span style={{ transform: "translateY(-1px)" }}>→</span>
      </div>
    </div>

    {/* footer */}
    <div
      style={{
        position: "absolute",
        bottom: 24,
        left: 0,
        width: "100%",
        textAlign: "center",
        fontFamily: ui,
        fontWeight: 500,
        fontSize: 17,
        color: C.inkDim,
      }}
    >
      Competitor features per each plugin's public Creator Store listing, May 2026.
    </div>
  </AbsoluteFill>
);
