// Handcrafted 56x26 integer pixel-art vignette animator (featuring the signature TAO "pull phone from pocket" scene)
// + live character-by-character typewriter & backspace-delete kinetic text canvas.
import * as THREE from "three";
import { BEATS, BEAT_SEC } from "./score.js";

export const SCENE_W = 56;
export const SCENE_H = 26;
export const CARD_W = 740;
export const CARD_H = 244;

const cssRgb = (c, a = 1) => (a >= 1 ? `rgb(${c[0]},${c[1]},${c[2]})` : `rgba(${c[0]},${c[1]},${c[2]},${a})`);

// Live typewriter + backspace-delete typography canvas.
// Redraws ONLY when the discrete character count, cursor blink, or beat changes -> near-zero runtime cost.
export function createTypewriterCard() {
  const CARD_DPR = 2;
  const canvas = document.createElement("canvas");
  canvas.width = CARD_W * CARD_DPR;
  canvas.height = CARD_H * CARD_DPR;
  const g = canvas.getContext("2d");
  g.setTransform(CARD_DPR, 0, 0, CARD_DPR, 0, 0);

  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.NoColorSpace;
  texture.minFilter = THREE.LinearFilter;
  texture.magFilter = THREE.LinearFilter;
  texture.generateMipmaps = false;

  let cfg = {
    lang: "zh",
    light: false,
    ink: [245, 244, 240],
    muted: [142, 141, 137],
    accent: "#D97757",
  };
  let measured = [];
  let lastKey = "";

  function fontHeadline(zh, lineLen) {
    const size = zh ? (lineLen >= 10 ? 50 : 56) : (lineLen >= 21 ? 42 : 46);
    return `700 ${size}px -apple-system, "PingFang SC", "SF Pro Display", sans-serif`;
  }

  function measureAll() {
    const zh = cfg.lang !== "en";
    const list = BEATS[zh ? "zh" : "en"];
    measured = list.map((beat) => {
      const chars1 = Array.from(beat.line1);
      const chars2 = Array.from(beat.line2);
      const f1 = fontHeadline(zh, chars1.length);
      const f2 = fontHeadline(zh, chars2.length);
      g.font = f1;
      const w1 = g.measureText(beat.line1).width;
      g.font = f2;
      const w2 = g.measureText(beat.line2).width;
      g.font = `600 20px Menlo, "SF Mono", "PingFang SC", ui-monospace, monospace`;
      const kw = g.measureText(beat.kicker).width;
      return { beat, chars1, chars2, f1, f2, w1, w2, kw };
    });
    lastKey = "";
  }

  // Compute exact visible character counts (n1, n2), active cursor row, and kicker/sub visibility for localSec in [0, BEAT_SEC).
  function stateAt(m, localSec) {
    const c1 = m.chars1.length;
    const c2 = m.chars2.length;
    const total = c1 + c2;

    const TYPE_END = 0.72;              // crisp fast typewriter in (0.00 -> 0.72s)
    const DEL_START = BEAT_SEC - 0.74;  // snappy backspace delete out (2.86 -> 3.54s)
    const DEL_END = BEAT_SEC - 0.06;    // brief 60ms cursor pivot before next sentence starts

    let n1 = c1;
    let n2 = c2;
    let cursorLine = 2;
    let typingOrDeleting = false;
    let metaAlpha = 1;

    if (localSec < TYPE_END) {
      typingOrDeleting = true;
      const p = Math.max(0, Math.min(1, localSec / TYPE_END));
      const typed = Math.floor(p * total + 0.001);
      if (typed <= c1) {
        n1 = typed;
        n2 = 0;
        cursorLine = 1;
      } else {
        n1 = c1;
        n2 = Math.min(c2, typed - c1);
        cursorLine = 2;
      }
      metaAlpha = Math.min(1, Math.max(0, (localSec - 0.12) / 0.28));
    } else if (localSec >= DEL_START) {
      typingOrDeleting = true;
      const p = Math.max(0, Math.min(1, (localSec - DEL_START) / (DEL_END - DEL_START)));
      // Delete in reverse: Line 2 backspaces first, then Line 1 backspaces down to 0!
      const remaining = Math.max(0, total - Math.ceil(p * total));
      if (remaining > c1) {
        n1 = c1;
        n2 = remaining - c1;
        cursorLine = 2;
      } else {
        n1 = remaining;
        n2 = 0;
        cursorLine = 1;
      }
      metaAlpha = Math.max(0, 1 - (localSec - DEL_START) / 0.28);
    }

    // Cursor stays solid while actively typing/backspacing, and blinks crisply at 2.5 Hz while holding!
    const cursorOn = typingOrDeleting ? true : (Math.floor((localSec - TYPE_END) * 2.5) % 2 === 0);
    // Quantize metaAlpha to 4 steps so we don't redraw every single frame unnecessarily.
    const metaStep = Math.round(metaAlpha * 4);
    return { n1, n2, cursorLine, cursorOn, metaStep, typingOrDeleting };
  }

  return {
    texture,
    setTheme({ lang, light, ink, muted, accent }) {
      cfg = { lang: lang === "en" ? "en" : "zh", light, ink, muted, accent };
      measureAll();
    },
    // Returns true when a character was typed or deleted (can be used to trigger subtle pixel keystroke sparks).
    render(beatIndex, localSec) {
      const m = measured[beatIndex];
      if (!m) return false;
      const st = stateAt(m, localSec);
      const key = `${beatIndex}:${st.n1}:${st.n2}:${st.cursorLine}:${st.cursorOn ? 1 : 0}:${st.metaStep}:${cfg.light ? 1 : 0}:${cfg.lang}`;
      if (key === lastKey) return false;
      const prevChars = lastKey ? lastKey.split(":").slice(1, 3).join(":") : "";
      const nextChars = `${st.n1}:${st.n2}`;
      lastKey = key;

      const zh = cfg.lang !== "en";
      const inkCss = cssRgb(cfg.ink);
      const mutedCss = cssRgb(cfg.muted);
      const cx = CARD_W / 2;

      g.clearRect(0, 0, CARD_W, CARD_H);

      // 1. Pixel-chamfered monospace kicker pill
      if (st.metaStep > 0) {
        g.save();
        g.globalAlpha = st.metaStep / 4;
        const pillW = Math.round(m.kw + 40);
        const pillH = 36;
        const px = Math.round(cx - pillW / 2);
        const py = 12;
        const pillFill = cfg.light ? "rgba(24,24,23,0.06)" : "rgba(245,244,240,0.08)";
        const pillBorder = cfg.light ? "rgba(24,24,23,0.14)" : "rgba(245,244,240,0.16)";

        g.fillStyle = pillFill;
        g.fillRect(px + 4, py, pillW - 8, pillH);
        g.fillRect(px, py + 4, pillW, pillH - 8);
        g.fillStyle = pillBorder;
        g.fillRect(px + 4, py, pillW - 8, 2);
        g.fillRect(px + 4, py + pillH - 2, pillW - 8, 2);
        g.fillRect(px, py + 4, 2, pillH - 8);
        g.fillRect(px + pillW - 2, py + 4, 2, pillH - 8);
        g.fillStyle = cfg.accent;
        g.fillRect(px + 12, py + 14, 7, 7);

        g.font = `600 20px Menlo, "SF Mono", "PingFang SC", ui-monospace, monospace`;
        g.textAlign = "center";
        g.textBaseline = "middle";
        g.fillStyle = mutedCss;
        g.fillText(m.beat.kicker, cx + 6, py + pillH / 2 + 1);
        g.restore();
      }

      // 2. Headline Line 1 (left-anchored to final centered origin so characters never wobble while typing/deleting!)
      const y1 = 98;
      const y2 = 162;
      g.textAlign = "left";
      g.textBaseline = "middle";

      g.font = m.f1;
      const s1 = m.chars1.slice(0, st.n1).join("");
      const x1Start = Math.round(cx - m.w1 / 2);
      if (s1.length > 0) {
        g.fillStyle = inkCss;
        g.fillText(s1, x1Start, y1);
      }
      const w1Cur = s1.length > 0 ? g.measureText(s1).width : 0;

      // 3. Headline Line 2 (signature terracotta accent)
      g.font = m.f2;
      const s2 = m.chars2.slice(0, st.n2).join("");
      const x2Start = Math.round(cx - m.w2 / 2);
      if (s2.length > 0) {
        g.fillStyle = cfg.accent;
        g.fillText(s2, x2Start, y2);
      }
      const w2Cur = s2.length > 0 ? g.measureText(s2).width : 0;

      // 4. Crisp live terracotta pixel block cursor marching with the typing/deleting tip!
      if (st.cursorOn) {
        g.fillStyle = cfg.accent;
        if (st.cursorLine === 1) {
          const curX = st.n1 === 0 ? Math.round(cx - 6) : Math.round(x1Start + w1Cur + 8);
          g.fillRect(curX, y1 - 23, 12, 46);
        } else {
          const curX = Math.round(x2Start + w2Cur + 8);
          g.fillRect(curX, y2 - 23, 12, 46);
        }
      }

      // 5. Crisp micro-caption
      if (st.metaStep > 0) {
        g.save();
        g.globalAlpha = st.metaStep / 4;
        g.font = `500 ${zh ? 22 : 20}px -apple-system, "PingFang SC", "SF Pro Text", sans-serif`;
        g.textAlign = "center";
        g.textBaseline = "middle";
        g.fillStyle = mutedCss;
        g.fillText(m.beat.sub, cx, 218);
        g.restore();
      }

      texture.needsUpdate = true;
      return prevChars !== "" && prevChars !== nextChars;
    },
  };
}

// Animated 56x26 pixel-art vignette canvas rendered on demand whenever the quantized frame changes.
export function createPixelVignette() {
  const canvas = document.createElement("canvas");
  canvas.width = SCENE_W;
  canvas.height = SCENE_H;
  const g = canvas.getContext("2d");
  g.imageSmoothingEnabled = false;

  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.NoColorSpace;
  texture.magFilter = THREE.NearestFilter;
  texture.minFilter = THREE.NearestFilter;
  texture.generateMipmaps = false;

  let pal = {
    ink: "#f5f4f0",
    muted: "#8e8d89",
    dim: "#484744",
    pocketFill: "#262523",
    accent: "#D97757",
    green: "#34D399",
    blue: "#60A5FA",
    amber: "#FBBF24",
    surface: "#1f1f1d",
    light: false,
  };
  let lastKey = "";

  const px = (x, y, c, w = 1, h = 1) => {
    g.fillStyle = c;
    g.fillRect(Math.round(x), Math.round(y), Math.round(w), Math.round(h));
  };

  const box = (x, y, w, h, border, fill = null) => {
    if (fill) px(x + 1, y + 1, fill, w - 2, h - 2);
    px(x + 1, y, border, w - 2, 1);
    px(x + 1, y + h - 1, border, w - 2, 1);
    px(x, y + 1, border, 1, h - 2);
    px(x + w - 1, y + 1, border, 1, h - 2);
  };

  const drawPhone = (x, y, glow = false) => {
    box(x, y, 9, 13, glow ? pal.accent : pal.ink, pal.surface);
    px(x + 3, y + 2, pal.dim, 3, 1);
  };

  const drawCheck = (x, y, c) => {
    px(x, y + 2, c);
    px(x + 1, y + 3, c);
    px(x + 2, y + 2, c);
    px(x + 3, y + 1, c);
    px(x + 4, y, c);
  };

  // Beat 0: SIGNATURE TAO ("掏") SCENE — Pulling the phone UP out of a stitched denim/jacket pocket -> beaming to host!
  function drawScene0(frame) {
    // Pocket anchor on left (x=6..23, lip at y=15, bottom at y=23)
    const lipY = 15;

    // Phone vertical rise choreography across 18 frames (0..17):
    //   0..2:  tucked inside pocket with top peeking out + terracotta notification ping
    //   3..8:  smoothly "掏" (pulled upward out of pocket with upward motion lines & sparkles!)
    //   9..14: floating cleanly above pocket, screen illuminated, firing signal packets to Mac host!
    //   15..17: gentle settle right back down for seamless handoff
    const riseCurve = [13, 13, 12, 10, 8, 6, 4, 3, 2, 2, 2, 2, 2, 2, 2, 3, 5, 8];
    const phoneY = riseCurve[Math.min(riseCurve.length - 1, frame)];
    const phoneX = 10;
    const pulling = frame >= 3 && frame <= 8;
    const outOfPocket = frame >= 7 && frame <= 15;

    // 1. Draw phone clipped cleanly ABOVE the pocket lip so it genuinely slides out FROM INSIDE the pocket!
    g.save();
    g.beginPath();
    g.rect(0, 0, SCENE_W, lipY + 1);
    g.clip();
    drawPhone(phoneX, phoneY, pulling || outOfPocket);
    if (frame >= 5) {
      // Screen wakes up as soon as it clears the pocket!
      px(phoneX + 2, phoneY + 4, pal.accent, 4, 1);
      px(phoneX + 2, phoneY + 6, pal.ink, 5, 1);
      px(phoneX + 2, phoneY + 8, pal.green, 3, 1);
      if (outOfPocket) px(phoneX + 6, phoneY + 8, pal.amber, 1, 1);
    }
    g.restore();

    // 2. Classic stitched pixel pocket in front of the lower part of the phone!
    // Pocket interior fill with chamfered lower corners
    px(7, lipY + 1, pal.pocketFill, 15, 6);
    px(8, lipY + 7, pal.pocketFill, 13, 1);
    // Crisp pocket border
    px(6, lipY, pal.ink, 17, 1);          // top pocket opening rim
    px(6, lipY + 1, pal.ink, 1, 6);       // left side
    px(22, lipY + 1, pal.ink, 1, 6);      // right side
    px(7, lipY + 7, pal.ink, 1, 1);       // chamfered bottom-left
    px(21, lipY + 7, pal.ink, 1, 1);      // chamfered bottom-right
    px(8, lipY + 8, pal.ink, 13, 1);      // bottom seam
    // Metallic corner rivets + iconic terracotta dashed pocket stitching!
    px(7, lipY, pal.amber, 1, 1);
    px(21, lipY, pal.amber, 1, 1);
    for (let sx = 9; sx <= 19; sx += 2) px(sx, lipY + 2, pal.accent, 1, 1);
    px(8, lipY + 4, pal.dim, 1, 2);
    px(20, lipY + 4, pal.dim, 1, 2);

    // 3. Playful pixel "掏" motion lines & sparks during pull-out!
    if (frame <= 2) {
      // Little ping alert peeking above the pocket before pulling out
      if (frame % 2 === 0) {
        px(14, 9, pal.accent, 1, 2);
        px(14, 12, pal.amber, 1, 1);
      }
    } else if (pulling) {
      // Crisp upward motion trails flanking the rising phone
      px(7, phoneY + 5, pal.accent, 1, 3);
      px(21, phoneY + 4, pal.accent, 1, 3);
      px(6, phoneY + 2, pal.amber, 1, 1);
      px(22, phoneY + 1, pal.amber, 1, 1);
    }

    // 4. Right side: Host Computer (Mac/Windows) + wireless signal beam once phone is pulled out!
    const hostLit = outOfPocket && frame >= 10;
    box(35, 6, 16, 12, hostLit ? pal.ink : pal.muted, pal.surface);
    px(33, 19, pal.muted, 20, 1); // desktop stand / base
    px(38, 9, pal.accent, 2, 1);
    px(41, 9, hostLit ? pal.ink : pal.dim, hostLit ? 6 : 3, 1);
    px(38, 12, hostLit ? pal.green : pal.dim, hostLit ? 8 : 4, 1);
    px(38, 14, pal.dim, 5, 1);
    px(48, 8, hostLit ? pal.green : pal.dim, 1, 1);

    // Dashed wireless link + flying terracotta packet when phone is out!
    for (let x = 22; x <= 33; x += 2) px(x, 11, pal.dim, 1, 1);
    if (outOfPocket) {
      const pPos = 22 + (((frame - 7) * 3) % 12);
      px(pPos, 11, pal.accent, 2, 1);
      if (pPos > 23) px(pPos - 2, 11, pal.amber, 1, 1);
    }
  }

  function drawScene1(frame) {
    // Beat 1: AI Terminal streaming code + tactile one-handed [ ✓ ] approve keycap
    box(5, 4, 26, 18, pal.ink, pal.surface);
    px(7, 6, pal.accent, 1, 1);
    px(9, 6, pal.amber, 1, 1);
    px(11, 6, pal.green, 1, 1);
    px(6, 8, pal.dim, 24, 1);
    const w1 = 6 + ((frame * 2) % 11);
    const w2 = 4 + (((frame + 3) * 2) % 13);
    px(8, 11, pal.accent, 2, 1);
    px(11, 11, pal.ink, w1, 1);
    px(8, 14, pal.blue, 2, 1);
    px(11, 14, pal.muted, w2, 1);
    px(8, 17, pal.green, 2, 1);
    px(11, 17, pal.green, frame % 8 >= 4 ? 12 : 5, 1);

    const pressed = frame % 12 >= 6 && frame % 12 <= 9;
    const by = pressed ? 9 : 8;
    if (!pressed) px(36, 19, pal.dim, 12, 1);
    box(35, by, 14, 10, pressed ? pal.green : pal.accent, pal.surface);
    drawCheck(39, by + 3, pressed ? pal.green : pal.ink);
    if (pressed) {
      px(34, 7, pal.green);
      px(49, 7, pal.green);
      px(49, 19, pal.amber);
    }
  }

  function drawScene2(frame) {
    // Beat 2: Hotpot / Steaming Coffee Mug + Phone ping -> 10s tap approve ✓
    const steamShift = frame % 4;
    for (let s = 0; s < 3; s++) {
      const sx = 10 + s * 4;
      const wave = ((frame + s) % 2 === 0) ? 0 : 1;
      px(sx + wave, 3 + ((3 - steamShift + s) % 3), pal.muted, 1, 1);
      px(sx + 1 - wave, 6 + ((2 - steamShift + s) % 2), pal.dim, 1, 1);
    }
    box(8, 10, 14, 9, pal.ink, pal.surface);
    px(9, 11, pal.accent, 12, 2);
    px(22, 12, pal.ink, 2, 1);
    px(24, 13, pal.ink, 1, 3);
    px(22, 16, pal.ink, 2, 1);
    px(6, 20, pal.muted, 18, 1);

    const approved = frame >= 8;
    drawPhone(36, 6, !approved);
    if (!approved) {
      const blink = frame % 4 < 2;
      px(40, 10, pal.accent, 1, 3);
      px(40, 14, pal.accent, 1, 1);
      if (blink) {
        px(46, 5, pal.accent, 2, 2);
        px(33, 8, pal.amber, 1, 1);
      }
    } else {
      drawCheck(38, 11, pal.green);
      if (frame < 13) {
        px(34, 6, pal.green);
        px(46, 7, pal.green);
        px(46, 17, pal.amber);
      }
    }
  }

  function drawScene3(frame) {
    // Beat 3: Commute / Travel — pixel bullet train gliding + prompt beam up to host
    px(3, 21, pal.dim, 50, 1);
    for (let x = 4 - (frame % 4); x < 52; x += 4) {
      if (x >= 3) px(x, 22, pal.muted, 2, 1);
    }
    const bob = frame % 6 === 0 ? -1 : 0;
    const ty = 13 + bob;
    px(6, ty, pal.ink, 21, 1);
    px(5, ty + 1, pal.ink, 24, 1);
    px(5, ty + 2, pal.surface, 25, 4);
    px(5, ty + 2, pal.ink, 1, 5);
    px(30, ty + 2, pal.ink, 1, 2);
    px(31, ty + 4, pal.ink, 1, 2);
    px(5, ty + 6, pal.ink, 27, 1);
    px(7, ty + 5, pal.accent, 23, 1);
    for (let wx = 8; wx <= 20; wx += 4) px(wx, ty + 2, pal.amber, 2, 2);
    px(25, ty + 2, pal.blue, 3, 2);

    box(35, 3, 16, 8, pal.accent, pal.surface);
    px(37, 6, pal.accent, 2, 1);
    px(40, 6, pal.ink, 4 + (frame % 4), 1);
    px(37, 8, pal.muted, 7, 1);
    const sy = 15 - (frame % 4);
    px(42, sy, pal.accent, 1, 1);
    px(44, sy - 1, pal.amber, 1, 1);
  }

  function drawScene4(frame) {
    // Beat 4: Couch & Chill — cozy pixel sofa + floating remote desktop monitor deploying ✓
    px(8, 3, frame % 6 < 3 ? pal.amber : pal.dim);
    px(18, 2, frame % 8 < 4 ? pal.ink : pal.dim);
    px(27, 4, frame % 6 >= 3 ? pal.accent : pal.dim);

    box(7, 10, 18, 7, pal.ink, pal.surface);
    px(6, 14, pal.ink, 3, 5);
    px(23, 14, pal.ink, 3, 5);
    px(9, 16, pal.accent, 14, 2);
    px(8, 19, pal.muted, 16, 1);
    px(8, 20, pal.dim, 2, 1);
    px(22, 20, pal.dim, 2, 1);

    box(32, 6, 18, 12, pal.ink, pal.surface);
    px(38, 18, pal.muted, 6, 1);
    px(36, 19, pal.muted, 10, 1);
    const prog = Math.min(12, 2 + frame);
    px(35, 10, pal.dim, 12, 2);
    px(35, 10, pal.green, prog, 2);
    if (prog >= 12) {
      drawCheck(38, 13, pal.green);
    } else {
      px(35, 14, pal.muted, 7, 1);
    }
  }

  function drawScene5(frame) {
    // Beat 5: Pocket Compute Finale — central pixel hub radiating signals to all 8 AI agents
    const cx = 28;
    const cy = 13;
    box(cx - 5, cy - 5, 11, 11, pal.accent, pal.surface);
    px(cx, cy, pal.accent);
    const rays = [
      [0, -3], [2, -2], [3, 0], [2, 2], [0, 3], [-2, 2], [-3, 0], [-2, -2],
    ];
    rays.forEach(([dx, dy], i) => {
      const lit = (i === (frame % 8)) ? pal.amber : pal.accent;
      px(cx + Math.sign(dx), cy + Math.sign(dy), lit);
      px(cx + dx, cy + dy, lit);
    });
    const r = 8 + (frame % 6);
    if (cx - r >= 4) {
      px(cx - r, cy - 2, pal.muted);
      px(cx - r, cy, pal.accent);
      px(cx - r, cy + 2, pal.muted);
    }
    if (cx + r <= 51) {
      px(cx + r, cy - 2, pal.muted);
      px(cx + r, cy, pal.accent);
      px(cx + r, cy + 2, pal.muted);
    }
    const colors = [pal.accent, pal.blue, pal.green, pal.amber];
    const pts = [[10, 6], [44, 6], [10, 18], [44, 18]];
    pts.forEach(([x, y], i) => {
      const active = (frame + i * 2) % 8 < 3;
      px(x, y, active ? colors[i] : pal.dim, 2, 2);
    });
  }

  return {
    texture,
    setTheme({ light, ink, muted, accent, surface }) {
      pal = {
        ink: cssRgb(ink),
        muted: cssRgb(muted),
        dim: light ? "rgba(24,24,23,0.22)" : "rgba(245,244,240,0.22)",
        pocketFill: light ? "#EFECE4" : "#282725",
        accent,
        green: light ? "#059669" : "#34D399",
        blue: light ? "#2563EB" : "#60A5FA",
        amber: light ? "#D97706" : "#FBBF24",
        surface: cssRgb(surface),
        light,
      };
      lastKey = "";
    },
    render(beatIndex, localProgress) {
      // Quantize each 3.6s beat into 18 crisp pixel animation steps (5 fps classic pixel cadence).
      const frame = Math.min(17, Math.max(0, Math.floor(localProgress * 18)));
      const key = `${beatIndex}:${frame}:${pal.light ? 1 : 0}`;
      if (key === lastKey) return;
      lastKey = key;
      g.clearRect(0, 0, SCENE_W, SCENE_H);
      switch (beatIndex) {
        case 0: drawScene0(frame); break;
        case 1: drawScene1(frame); break;
        case 2: drawScene2(frame); break;
        case 3: drawScene3(frame); break;
        case 4: drawScene4(frame); break;
        default: drawScene5(frame); break;
      }
      texture.needsUpdate = true;
    },
  };
}
