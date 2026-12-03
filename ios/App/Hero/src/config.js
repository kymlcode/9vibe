// Settings from the app (window.__VIBE_HERO_CONFIG__, injected before this script runs) and the bridge back to it.
import claude from "../logos/claude.svg";
import kimi from "../logos/kimi.svg";
import openai from "../logos/openai.svg";
import zai from "../logos/zai.svg";
import claudecode from "../logos/claudecode.svg";
import grok from "../logos/grok.svg";
import antigravity from "../logos/antigravity.svg";
import opencode from "../logos/opencode.svg";

// Dock order alternates warm and cool pixel brand colours across all 8 supported AI coding agents.
export const AGENTS = [
  { id: "claude", svg: claude, color: "#D97757" },
  { id: "kimi", svg: kimi, color: "#1783FF" },
  { id: "openai", svg: openai, color: "#19C37D" },
  { id: "zai", svg: zai, color: "#5B7CFF" },
  { id: "claudecode", svg: claudecode, color: "#E39A6F" },
  { id: "grok", svg: grok, color: "#C9D1DE" },
  { id: "antigravity", svg: antigravity, color: "#8E7CFF" },
  { id: "opencode", svg: opencode, color: "#F0C27A" },
];

// The welcome screen's exact colours (IOSWelcomeAuthView.WelcomeAuthPalette), sRGB 0-255.
export const PALETTE = {
  dark: { bg: [20, 20, 19], ink: [245, 244, 240], muted: [142, 141, 137], surface: [31, 31, 29] },
  light: { bg: [250, 249, 245], ink: [24, 24, 23], muted: [115, 114, 108], surface: [255, 255, 255] },
  accent: "#D97757",
};

const DEFAULTS = {
  theme: "dark",
  lang: null,
  active: true,
  reduceMotion: false,
  lowPower: false,
  debug: false,
  platform: null,
  // The free area between the top bar and the tagline, {top, bottom} in CSS px from the top of the page.
  stage: null,
  bg: null,
};

export function readConfig() {
  const injected = window.__VIBE_HERO_CONFIG__ || {};
  const cfg = { ...DEFAULTS, ...injected };
  const media = (q) => typeof window.matchMedia === "function" && window.matchMedia(q).matches;
  if (!injected.theme && media("(prefers-color-scheme: light)")) cfg.theme = "light";
  if (injected.reduceMotion === undefined && media("(prefers-reduced-motion: reduce)")) cfg.reduceMotion = true;
  if (!cfg.lang) {
    const nav = (typeof navigator !== "undefined" && navigator.language) ? navigator.language.toLowerCase() : "zh";
    cfg.lang = nav.startsWith("zh") ? "zh" : "en";
  }
  const query = new URLSearchParams(window.location.search);
  if (query.get("theme")) cfg.theme = query.get("theme") === "light" ? "light" : "dark";
  if (query.get("lang")) cfg.lang = query.get("lang") === "en" ? "en" : "zh";
  if (query.has("debug")) cfg.debug = true;
  if (query.has("reduceMotion")) cfg.reduceMotion = true;
  return cfg;
}

export function notifyApp(message) {
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vibeHero;
  if (handler) handler.postMessage(message);
}
