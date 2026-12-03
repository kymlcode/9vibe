// Run with Node 24+ and the local reference checkout as the argument.
import { mkdirSync, copyFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const checkout = resolve(process.argv[2]);
const upstream = await import(pathToFileURL(resolve(checkout, "packages/shared/src/themePalettes.ts")));
const resource = new URL("../../mac/MacCore/Sources/MacCore/ThemeResources/", import.meta.url);

// SwiftUI consumes sRGB. Keep every role and both appearances from the reference library.
function sRGB(value) {
  if (/^#[\da-f]{6}$/i.test(value)) return value;
  const match = /^oklch\(([\d.]+) ([\d.]+) ([-\d.]+)\)$/.exec(value);
  if (!match) throw new Error(`Unsupported theme color ${value}`);
  const [, lightness, chroma, hue] = match.map(Number);
  const a = chroma * Math.cos(hue * Math.PI / 180);
  const b = chroma * Math.sin(hue * Math.PI / 180);
  const l = (lightness + 0.3963377774 * a + 0.2158037573 * b) ** 3;
  const m = (lightness - 0.1055613458 * a - 0.0638541728 * b) ** 3;
  const s = (lightness - 0.0894841775 * a - 1.291485548 * b) ** 3;
  const channels = [4.0767416621*l - 3.3077115913*m + 0.2309699292*s,
    -1.2684380046*l + 2.6097574011*m - 0.3413193965*s, -0.0041960863*l - 0.7034186147*m + 1.707614701*s];
  return "#" + channels.map(n => {
    const v = n <= 0.0031308 ? 12.92*n : 1.055*n ** (1/2.4) - 0.055;
    return Math.round(255 * Math.max(0, Math.min(1, v))).toString(16).padStart(2, "0");
  }).join("");
}
const themes = [{ id: "t3-code", label: "T3 Code", appearance: "light",
  colors: upstream.T3_CODE_LIGHT_THEME_COLORS, variants: { dark: upstream.T3_CODE_DARK_THEME_COLORS } },
  ...upstream.BUILT_IN_THEMES].map(theme => {
  const variant = mode => Object.fromEntries(Object.entries(upstream.getThemeColorsForAppearance(theme, mode))
    .map(([key, value]) => [key, sRGB(value)]));
  return { id: theme.id, name: theme.label, light: variant("light"), dark: variant("dark") };
});
mkdirSync(resource, { recursive: true });
copyFileSync(resolve(checkout, "LICENSE"), new URL("T3-LICENSE.txt", resource));
writeFileSync(new URL("Themes.json", resource), JSON.stringify(themes, null, 2) + "\n");
