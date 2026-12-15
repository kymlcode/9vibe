#!/usr/bin/env node
// The TAO logos of the Android app as VectorDrawables, made from the same SVG files the iPhone app uses
// (ios/App/Sources/Resources/Assets.xcassets/Tao*.imageset) and from the brand kit (docs/brand/tao-brand-assets-kit).
//
//   node shared/tools/gen-android-logos.mjs [--check]
//
// Only the SVG subset these files use is read: g with translate/scale transforms, rect (with rx), and path with absolute M L Z.
// A transform is applied to the coordinates, so the output has no groups. --check writes nothing and exits 1 on a difference.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const assets = path.join(repoRoot, "ios/App/Sources/Resources/Assets.xcassets");
const kit = path.join(repoRoot, "docs/brand/tao-brand-assets-kit");
const drawable = path.join(repoRoot, "android/app/src/main/res/drawable");
const checkOnly = process.argv.includes("--check");

const imageset = (name, file) => path.join(assets, `${name}.imageset`, file);
const JOBS = [
  // In-app logos: the iPhone's Tao*.imageset, same names in snake case. The dp size is the size at the viewBox (512 or 1200x360).
  { src: imageset("TaoMarkLightBg", "tao-mark-for-light-bg.svg"), out: "tao_mark_light_bg", dp: [64, 64] },
  { src: imageset("TaoMarkDarkBg", "tao-mark-for-dark-bg.svg"), out: "tao_mark_dark_bg", dp: [64, 64] },
  { src: imageset("TaoHorizontalLightBg", "tao-horizontal-for-light-bg.svg"), out: "tao_horizontal_light_bg", dp: [120, 36] },
  { src: imageset("TaoHorizontalDarkBg", "tao-horizontal-for-dark-bg.svg"), out: "tao_horizontal_dark_bg", dp: [120, 36] },
  { src: imageset("TaoVerticalLightBg", "tao-vertical-for-light-bg.svg"), out: "tao_vertical_light_bg", dp: [80, 80] },
  { src: imageset("TaoVerticalDarkBg", "tao-vertical-for-dark-bg.svg"), out: "tao_vertical_dark_bg", dp: [80, 80] },
  // The launcher icon (adaptive: foreground and a one-colour version for themed icons; the background is a gradient written by hand).
  { src: path.join(kit, "01_app_icons/android-adaptive-foreground.svg"), out: "ic_launcher_foreground", dp: [108, 108] },
  { src: path.join(kit, "01_app_icons/android-adaptive-foreground.svg"), out: "ic_launcher_monochrome", dp: [108, 108], mono: "#FFFFFFFF" },
  // The status bar glyph of the task alerts: the mono mark of the tray kit, filled to the 24 dp glyph box (20 dp wide).
  { src: path.join(kit, "04_windows_tray_and_ico/tao-tray-mono-white.svg"), out: "ic_notification", dp: [24, 24], viewport: [24, 24], rootTransform: [20 / 535.8, 0, 0, 20 / 535.8, 12 - (20 / 535.8) * 535.8, 12 - (20 / 535.8) * 408.6], mono: "#FFFFFFFF" },
];

const IDENT = [1, 0, 0, 1, 0, 0];
const mul = (m, n) => [m[0] * n[0] + m[2] * n[1], m[1] * n[0] + m[3] * n[1], m[0] * n[2] + m[2] * n[3], m[1] * n[2] + m[3] * n[3], m[0] * n[4] + m[2] * n[5] + m[4], m[1] * n[4] + m[3] * n[5] + m[5]];

function parseTransform(text) {
  let m = IDENT;
  for (const t of (text ?? "").matchAll(/(translate|scale)\(([^)]*)\)/g)) {
    const v = t[2].split(/[\s,]+/).filter(Boolean).map(Number);
    m = mul(m, t[1] === "translate" ? [1, 0, 0, 1, v[0], v[1] ?? 0] : [v[0], 0, 0, v[1] ?? v[0], 0, 0]);
  }
  return m;
}
const attrs = (s) => Object.fromEntries([...s.matchAll(/([\w:-]+)="([^"]*)"/g)].map((m) => [m[1], m[2]]));
const num = (v) => String(Math.round(v * 1000) / 1000);
const color = (hex) => {
  const h = hex.replace("#", "").toUpperCase();
  return h.length === 6 ? `#FF${h}` : `#${h}`;
};

function pathFromRect(a, m) {
  const x = Number(a.x), y = Number(a.y), w = Number(a.width), h = Number(a.height), r = Number(a.rx ?? 0);
  const P = (px, py) => `${num(m[0] * px + m[4])},${num(m[3] * py + m[5])}`;
  const R = num(r * m[0]);
  if (!r) return `M${P(x, y)} L${P(x + w, y)} L${P(x + w, y + h)} L${P(x, y + h)} Z`;
  return `M${P(x + r, y)} L${P(x + w - r, y)} A${R},${R} 0 0 1 ${P(x + w, y + r)} L${P(x + w, y + h - r)} A${R},${R} 0 0 1 ${P(x + w - r, y + h)} L${P(x + r, y + h)} A${R},${R} 0 0 1 ${P(x, y + h - r)} L${P(x, y + r)} A${R},${R} 0 0 1 ${P(x + r, y)} Z`;
}
function pathFromData(d, m) {
  const out = [];
  for (const seg of d.matchAll(/([MLZ])\s*([^MLZ]*)/g)) {
    if (seg[1] === "Z") { out.push("Z"); continue; }
    const v = seg[2].split(/[\s,]+/).filter(Boolean).map(Number);
    if (v.length !== 2) throw new Error(`unsupported path segment: ${seg[0]}`);
    out.push(`${seg[1]}${num(m[0] * v[0] + m[4])},${num(m[3] * v[1] + m[5])}`);
  }
  if (/[^MLZ\d\s,.\-]/.test(d)) throw new Error(`unsupported path data: ${d}`);
  return out.join(" ");
}

function convert(job) {
  const svg = fs.readFileSync(job.src, "utf8");
  const svgRoot = attrs(svg.match(/<svg([^>]*)>/)[1]);
  const [, , vw, vh] = svgRoot.viewBox.split(/\s+/).map(Number);
  const stack = [{ m: IDENT, fill: null, rule: null }];
  let firstGroup = true;
  const paths = [];
  for (const tag of svg.matchAll(/<(\/?)(g|rect|path)\b([^>]*?)(\/?)>/g)) {
    const [, closing, name, rest, selfClosing] = tag;
    if (closing) { stack.pop(); continue; }
    const a = attrs(rest);
    const top = stack[stack.length - 1];
    // A job can replace the transform of the outermost group (the glyph box of the notification icon).
    const own = job.rootTransform && name === "g" && firstGroup ? job.rootTransform : parseTransform(a.transform);
    if (name === "g") firstGroup = false;
    const m = mul(top.m, own);
    const fill = a.fill ?? top.fill;
    const rule = a["fill-rule"] ?? top.rule;
    if (name === "g") { if (!selfClosing) stack.push({ m, fill, rule }); continue; }
    const data = name === "rect" ? pathFromRect(a, m) : pathFromData(a.d, m);
    const lines = [`    <path`, `        android:pathData="${data}"`];
    const fillColor = job.mono ?? color(fill);
    lines.push(`        android:fillColor="${fillColor}"`);
    if (rule === "evenodd") lines.push(`        android:fillType="evenOdd"`);
    if (a.stroke) {
      lines.push(`        android:strokeColor="${job.mono ?? color(a.stroke)}"`, `        android:strokeWidth="${num(Number(a["stroke-width"]) * m[0])}"`);
      if (a["stroke-linejoin"]) lines.push(`        android:strokeLineJoin="${a["stroke-linejoin"]}"`);
    }
    paths.push(lines.join("\n") + " />");
  }
  const [vpw, vph] = job.viewport ?? [vw, vh];
  return `<?xml version="1.0" encoding="utf-8"?>
<!-- Generated by shared/tools/gen-android-logos.mjs from ${path.relative(repoRoot, job.src)}. Do not edit by hand. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="${job.dp[0]}dp"
    android:height="${job.dp[1]}dp"
    android:viewportWidth="${vpw}"
    android:viewportHeight="${vph}">
${paths.join("\n")}
</vector>
`;
}

let different = 0;
for (const job of JOBS) {
  const file = path.join(drawable, `${job.out}.xml`);
  const content = convert(job);
  if (fs.existsSync(file) && fs.readFileSync(file, "utf8") === content) continue;
  different++;
  if (checkOnly) { console.log(`differs: ${path.relative(repoRoot, file)}`); continue; }
  fs.mkdirSync(drawable, { recursive: true });
  fs.writeFileSync(file, content);
}
console.log(`${JOBS.length} logo drawables, ${different} ${checkOnly ? "differ" : "written"}`);
process.exitCode = checkOnly && different ? 1 : 0;
