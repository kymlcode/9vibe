// 9Vibe login hero: a flat, interactive pixel-art kinetic flash WebGL (Three.js) animation with a seamless 18 s
// 6-beat loop, shown behind the sign-in buttons. Zero audio, zero network requests. See ../README.md.
import * as THREE from "three";
import { AGENTS, PALETTE, readConfig, notifyApp } from "./config.js";
import { makeLogoTextures } from "./textures.js";
import { createScene } from "./scene.js";
import { STILL } from "./score.js";

THREE.ColorManagement.enabled = false;

async function boot() {
  const cfg = readConfig();
  const canvas = document.getElementById("hero");
  const renderer = new THREE.WebGLRenderer({
    canvas,
    antialias: false,
    alpha: false,
    depth: false,
    stencil: false,
    powerPreference: "low-power",
    preserveDrawingBuffer: false,
  });
  renderer.outputColorSpace = THREE.LinearSRGBColorSpace;

  const world = createScene({
    agents: AGENTS,
    accent: PALETTE.accent,
    onHaptic: (style) => notifyApp({ type: "haptic", style }),
  });

  // Theme & language: update shader palette, pre-render kinetic flash slides, and re-rasterize 24x24 pixel logos.
  let themeToken = 0;
  async function applyTheme() {
    const token = ++themeToken;
    const light = cfg.theme === "light";
    const pal = light ? PALETTE.light : PALETTE.dark;
    const bg = Array.isArray(cfg.bg) && cfg.bg.length === 3 ? cfg.bg : pal.bg;
    document.documentElement.style.background = `rgb(${bg[0]}, ${bg[1]}, ${bg[2]})`;
    world.setTheme({ light, lang: cfg.lang, bg, ink: pal.ink, muted: pal.muted, surface: pal.surface });
    const logos = await makeLogoTextures(AGENTS, `rgb(${pal.ink.join(",")})`);
    if (token !== themeToken) return logos.forEach((t) => t.dispose());
    world.setLogos(logos);
    if (!clock.running) draw(0);
  }

  // Quality: device density up to 2x, stepped down if frames run long.
  const quality = { scale: 1, frames: 0, total: 0, steps: 0 };
  let pixelRatio = 1;
  function resize() {
    const width = Math.max(1, window.innerWidth);
    const height = Math.max(1, window.innerHeight);
    const cap = cfg.lowPower ? 1.5 : 2;
    pixelRatio = Math.max(1, Math.min(window.devicePixelRatio || 1, cap) * quality.scale);
    renderer.setPixelRatio(pixelRatio);
    renderer.setSize(width, height, false);
    world.setLayout(width, height, cfg.stage, cfg.platform);
    if (!clock.running) draw(0);
  }

  const clock = { t: cfg.reduceMotion ? STILL : 0.16, last: performance.now(), running: false };
  const clockNow = () => clock.t + (clock.running ? (performance.now() - clock.last) / 1000 : 0);

  let readySent = false;
  function draw(dt) {
    world.update(clock.t, dt, pixelRatio);
    renderer.render(world.scene, world.camera);
    if (!readySent) {
      readySent = true;
      canvas.classList.add("on");
      notifyApp({ type: "ready" });
    }
  }

  function adaptQuality(dt) {
    if (quality.steps >= 2 || dt <= 0) return;
    quality.frames += 1;
    quality.total += dt;
    if (quality.frames < 120) return;
    const average = quality.total / quality.frames;
    quality.frames = 0;
    quality.total = 0;
    if (average < 1 / 48) return;
    quality.steps += 1;
    quality.scale = Math.max(0.6, quality.scale - 0.2);
    resize();
  }

  let rafId = 0;
  let warmup = 0;
  function frame(now) {
    rafId = requestAnimationFrame(frame);
    const dt = Math.min(0.1, Math.max(0, (now - clock.last) / 1000));
    clock.t += dt;
    clock.last = now;
    draw(dt);
    if (++warmup > 60) adaptQuality(dt);
  }

  let wantsActive = cfg.active !== false;
  function setRunning() {
    const on = wantsActive && !document.hidden && !cfg.reduceMotion;
    if (on === clock.running) return;
    if (on) {
      clock.running = true;
      clock.last = performance.now();
      rafId = requestAnimationFrame(frame);
    } else {
      clock.t = clockNow();
      clock.running = false;
      cancelAnimationFrame(rafId);
    }
  }
  document.addEventListener("visibilitychange", setRunning);

  // Direct pointer events (used in standalone desktop preview; iOS forwards stage gestures via window.vibeHero.pointer).
  let activePointer = null;
  canvas.addEventListener("pointerdown", (e) => {
    activePointer = e.pointerId;
    canvas.setPointerCapture(e.pointerId);
    world.onPointer("down", e.clientX, e.clientY);
    if (!clock.running) draw(0);
  });
  canvas.addEventListener("pointermove", (e) => {
    if (activePointer !== e.pointerId) return;
    world.onPointer("move", e.clientX, e.clientY);
    if (!clock.running) draw(0);
  });
  const endPointer = (e) => {
    if (activePointer !== e.pointerId) return;
    activePointer = null;
    world.onPointer("up", e.clientX, e.clientY);
  };
  canvas.addEventListener("pointerup", endPointer);
  canvas.addEventListener("pointercancel", endPointer);

  await applyTheme();
  resize();
  window.addEventListener("resize", resize);

  const api = {
    update(partial) {
      if (!partial || typeof partial !== "object") return;
      const themeChanged = partial.theme !== undefined && partial.theme !== cfg.theme;
      const langChanged = partial.lang !== undefined && partial.lang !== cfg.lang;
      const bgChanged = partial.bg !== undefined && JSON.stringify(partial.bg) !== JSON.stringify(cfg.bg);
      Object.assign(cfg, partial);
      if (themeChanged || langChanged || bgChanged) applyTheme();
      if (partial.stage !== undefined || partial.platform !== undefined) resize();
      if (partial.active !== undefined) wantsActive = Boolean(partial.active);
      if (partial.active !== undefined || partial.reduceMotion !== undefined) {
        if (cfg.reduceMotion) clock.t = STILL;
        setRunning();
        if (!clock.running) draw(0);
      }
    },
    pointer(phase, x, y) {
      if (!Number.isFinite(x) || !Number.isFinite(y)) return;
      world.onPointer(phase, x, y);
      if (!clock.running) draw(0);
    },
    destroy() {
      wantsActive = false;
      setRunning();
      renderer.dispose();
    },
  };
  if (cfg.debug) {
    api.frame = (t) => {
      clock.t = t;
      draw(0);
      return canvas.toDataURL("image/png");
    };
    api.state = () => ({ t: clock.t, running: clock.running, pixelRatio, lang: cfg.lang, layout: world.layout });
  }
  window.vibeHero = api;

  canvas.addEventListener("webglcontextlost", (e) => {
    e.preventDefault();
    notifyApp({ type: "failed", reason: "webgl context lost" });
  });

  draw(0);
  setRunning();
}

window.addEventListener("error", (e) => notifyApp({ type: "error", message: String(e.message || e) }));
boot().catch((err) => {
  notifyApp({ type: "failed", reason: String((err && err.message) || err) });
});
