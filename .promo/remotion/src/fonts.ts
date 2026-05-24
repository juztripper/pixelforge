import { loadFont as loadAnton } from "@remotion/google-fonts/Anton";
import { loadFont as loadInter } from "@remotion/google-fonts/Inter";

// Anton: loud condensed poster face for the big kinetic headlines.
export const { fontFamily: display } = loadAnton();

// Inter: clean UI face for small labels, subs and the brand mark.
export const { fontFamily: ui } = loadInter("normal", {
  weights: ["500", "600", "700", "800"],
  subsets: ["latin"],
});
