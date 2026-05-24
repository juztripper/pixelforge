export const FPS = 30;
export const WIDTH = 1920;
export const HEIGHT = 1080;

// composition seconds -> frames
export const SEC = (s: number) => Math.round(s * FPS);

// Light theme. Brand orange stays the accent; the capture magenta/green are
// transition-only. accentText is a deeper orange that stays legible on white.
export const C = {
  bg: "#EDEFF3",
  bg2: "#FFFFFF",
  ink: "#15171E",
  inkDim: "#5A6173",
  accent: "#FF8A00", // fills: marker, glow, CTA, tile edge, dot
  accentText: "#CB5F08", // accent words / kicker on white
  accentDeep: "#E5670A",
  magenta: "#FF2BD6",
  green: "#2ECC4A",
  line: "rgba(20,24,40,0.12)",
  cardBorder: "rgba(20,24,40,0.12)",
  shadow1: "rgba(28,32,56,0.18)",
  shadow2: "rgba(28,32,56,0.10)",
};
