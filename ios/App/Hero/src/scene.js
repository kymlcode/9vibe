// Flat, interactive Pixel Typewriter + Pocket-Pull WebGL composition on a unified logical pixel grid (CELL = 3 CSS px).
//   field:    pixel dot matrix, Bayer-dithered aura, upward agent bus traces & packets, 6-beat progress pips,
//             interactive finger trail, tap diamond ripples, and 1-pixel sparks.
//   vignette: 56x26 NearestFilter handcrafted pixel-art scene (incl. TAO pull-from-pocket animation) in a pixel frame.
//   textCard: live character-by-character typewriter + backspace-delete typography canvas (seamless cursor handoff).
//   tiles:    8 interactive pixel-bevel keycap tiles carrying 24x24 NearestFilter agent logos.
// Idle playback is a pure function of `t mod LOOP` (21.6 s, 6 beats), so frame(0) and frame(LOOP) are byte-identical.
import * as THREE from "three";
import { LOOP, BEAT_COUNT, BEAT_SEC, AGENT_COUNT, BEATS, wrap } from "./score.js";
import { SCENE_W, SCENE_H, CARD_W, CARD_H, createPixelVignette, createTypewriterCard } from "./pixelScenes.js";

const N = AGENT_COUNT;
const CELL = 3;
const MAX_TAP_RIPPLES = 4;
const MAX_SPARKS = 28;
const TILE_SPAN = 2.0;

const clamp01 = (x) => Math.min(1, Math.max(0, x));
const smooth = (a, b, x) => {
  const t = clamp01((x - a) / (b - a));
  return t * t * (3 - 2 * t);
};
const rgb = (c) => new THREE.Vector3(c[0] / 255, c[1] / 255, c[2] / 255);
const hex = (h) => {
  const c = new THREE.Color(h);
  return new THREE.Vector3(c.r, c.g, c.b);
};

const PIXEL_GLSL = /* glsl */ `
  float bayer4(vec2 cell) {
    vec2 m = mod(floor(cell), 4.0);
    int idx = int(m.x) + int(m.y) * 4;
    if (idx == 0) return 0.5 / 16.0;
    if (idx == 1) return 8.5 / 16.0;
    if (idx == 2) return 2.5 / 16.0;
    if (idx == 3) return 10.5 / 16.0;
    if (idx == 4) return 12.5 / 16.0;
    if (idx == 5) return 4.5 / 16.0;
    if (idx == 6) return 14.5 / 16.0;
    if (idx == 7) return 6.5 / 16.0;
    if (idx == 8) return 3.5 / 16.0;
    if (idx == 9) return 11.5 / 16.0;
    if (idx == 10) return 1.5 / 16.0;
    if (idx == 11) return 9.5 / 16.0;
    if (idx == 12) return 15.5 / 16.0;
    if (idx == 13) return 7.5 / 16.0;
    if (idx == 14) return 13.5 / 16.0;
    return 5.5 / 16.0;
  }

  float sdPixelBox(vec2 p, float h, float c) {
    vec2 a = abs(p);
    float box = max(a.x, a.y) - h;
    float diag = (a.x + a.y) - (2.0 * h - c);
    return max(box, diag);
  }
`;

const FIELD_VERT = /* glsl */ `
  void main() { gl_Position = vec4(position.xy, 0.0, 1.0); }
`;

const FIELD_FRAG = PIXEL_GLSL + /* glsl */ `
  uniform vec2 uCenterCell, uVignetteCell, uPointer;
  uniform float uDpr, uCell, uFadeCellY, uStageHalfW, uStageHalfH;
  uniform float uLight, uBeat, uBeatProg, uFlash, uPointerAlpha;
  uniform float uDockY, uBusY, uPipsY;
  uniform vec3 uBg, uInk, uAccent, uSurface;
  uniform float uAgentX[${N}];
  uniform vec3 uCol[${N}];
  uniform float uAct[${N}];
  uniform float uPacket[${N}];
  uniform vec4 uTapRipple[${MAX_TAP_RIPPLES}];
  uniform vec4 uSpark[${MAX_SPARKS}];

  vec3 over(vec3 dst, vec3 src, float a) { return mix(dst, src, clamp(a, 0.0, 1.0)); }

  vec3 colorByIndex(int idx) {
    for (int i = 0; i < ${N}; i++) {
      if (i == idx) return uCol[i];
    }
    return uAccent;
  }

  void main() {
    vec2 cell = floor(gl_FragCoord.xy / (uDpr * uCell));
    vec2 q = cell - uCenterCell;
    float b = bayer4(cell);

    float fadeVal = clamp((cell.y - (uFadeCellY - 5.0)) / 12.0, 0.0, 1.0);
    float fade = step(b, fadeVal);
    vec3 col = uBg;

    // 1. Soft Bayer-dithered warm terracotta aura behind the pixel viewfinder & typewriter text.
    vec2 aq = (cell - mix(uCenterCell, uVignetteCell, 0.45)) / vec2(uStageHalfW * 0.9, uStageHalfH * 0.72);
    float auraAmt = exp(-dot(aq, aq) * 1.45) * mix(0.24, 0.15, uLight) * (1.0 + uFlash * 0.6);
    if (auraAmt > b && fade > 0.5) {
      col = over(col, uAccent, mix(0.18, 0.12, uLight));
    }

    // 2. Interactive pointer Bayer-dithered glow (follows finger drag across the pixel stage).
    if (uPointerAlpha > 0.01 && fade > 0.5) {
      float pd = length(cell - uPointer);
      float pGlow = exp(-pow(pd / 11.0, 2.0)) * uPointerAlpha * 0.52;
      if (pGlow > b) {
        col = over(col, uAccent, mix(0.25, 0.17, uLight));
      }
    }

    // 3. Pixel dot matrix (1 logical pixel every 6 cells).
    vec2 gridMod = mod(q + 3.0, 6.0) - 3.0;
    if (abs(gridMod.x) < 0.1 && abs(gridMod.y) < 0.1 && fade > 0.5) {
      float radial = exp(-dot(q / vec2(uStageHalfW * 1.15, uStageHalfH * 1.1), q / vec2(uStageHalfW * 1.15, uStageHalfH * 1.1)));
      float pd = length(cell - uPointer);
      float pBoost = uPointerAlpha * exp(-pow(pd / 13.0, 2.0)) * 0.52;
      float dInt = mix(0.11, 0.14, uLight) * (0.25 + 0.75 * radial) + uFlash * 0.1 * radial + pBoost;
      col = over(col, pBoost > 0.18 ? uAccent : uInk, dInt);
    }

    // 4. Horizontal pixel bus line + vertical traces & upward packets from the 8 agent keycaps.
    if (fade > 0.5) {
      float minAx = uAgentX[0];
      float maxAx = uAgentX[${N - 1}];
      if (abs(cell.y - uBusY) < 0.5 && cell.x >= minAx && cell.x <= maxAx) {
        if (mod(cell.x, 2.0) < 0.5) {
          col = over(col, uInk, mix(0.12, 0.14, uLight));
        }
      }
      for (int i = 0; i < ${N}; i++) {
        float ax = uAgentX[i];
        float dx = abs(cell.x - ax);
        if (dx > 1.5) continue;
        float act = uAct[i];
        if (dx < 0.5 && cell.y >= uDockY && cell.y <= uBusY) {
          col = over(col, mix(uInk, uCol[i], act), mix(0.13, 0.16, uLight) + 0.45 * act);
        }
        if (dx < 0.6 && abs(cell.y - uBusY) < 0.6) {
          col = over(col, mix(uInk, uCol[i], act), mix(0.24, 0.25, uLight) + 0.55 * act);
        }
        float p = uPacket[i];
        if (p >= 0.0) {
          float py = floor(mix(uDockY, uBusY + 1.0, p) + 0.5);
          float behind = py - cell.y;
          if (dx < 0.6 && abs(behind) <= 0.6) {
            col = mix(uCol[i], vec3(1.0), 0.35 * (1.0 - uLight));
          } else if (dx < 0.6 && behind > 0.6 && behind <= 4.0) {
            col = over(col, uCol[i], 0.85 * (1.0 - behind / 4.5));
          }
        }
      }
    }

    // 5. 6-Beat Pixel Progress Indicator Pips below the 8-agent dock.
    if (cell.y >= uFadeCellY - 1.0 && abs(cell.y - uPipsY) <= 0.6) {
      float activeW = 10.0;
      float idleW = 3.0;
      float gap = 3.0;
      float totalW = activeW + float(${BEAT_COUNT - 1}) * idleW + float(${BEAT_COUNT - 1}) * gap;
      float cursor = floor(uCenterCell.x - totalW * 0.5);
      for (int k = 0; k < ${BEAT_COUNT}; k++) {
        bool isAct = abs(uBeat - float(k)) < 0.5;
        float w = isAct ? activeW : idleW;
        if (cell.x >= cursor && cell.x < cursor + w) {
          if (isAct) {
            float rel = (cell.x - cursor + 0.5) / w;
            col = rel <= uBeatProg ? uAccent : over(col, uInk, mix(0.22, 0.18, uLight));
          } else {
            col = over(col, uInk, mix(0.18, 0.16, uLight));
          }
        }
        cursor += w + gap;
      }
    }

    // 6. Interactive stepped pixel diamond ripples from background taps.
    if (fade > 0.5) {
      for (int k = 0; k < ${MAX_TAP_RIPPLES}; k++) {
        vec4 tr = uTapRipple[k];
        if (tr.z < 0.0) continue;
        float e = 1.0 - pow(1.0 - tr.z, 2.4);
        float rad = floor(mix(2.0, tr.w, e) + 0.5);
        float dMan = abs(cell.x - tr.x) + abs(cell.y - tr.y);
        float a = (1.0 - tr.z) * smoothstep(0.0, 0.08, tr.z);
        if (abs(dMan - rad) < 0.6 && a * 1.1 > b) {
          col = over(col, uAccent, mix(0.62, 0.52, uLight));
        }
      }
    }

    // 7. Interactive 1-pixel sparks.
    if (fade > 0.5) {
      for (int k = 0; k < ${MAX_SPARKS}; k++) {
        vec4 sp = uSpark[k];
        if (sp.z <= 0.01) continue;
        vec2 sd = abs(cell - sp.xy);
        if (max(sd.x, sd.y) < 0.55) {
          col = over(col, colorByIndex(int(sp.w + 0.5)), sp.z);
        }
      }
    }

    gl_FragColor = vec4(col, 1.0);
  }
`;

function makeField() {
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute("position", new THREE.Float32BufferAttribute([-1, -1, 0, 3, -1, 0, -1, 3, 0], 3));
  const uniforms = {
    uCenterCell: { value: new THREE.Vector2() },
    uVignetteCell: { value: new THREE.Vector2() },
    uPointer: { value: new THREE.Vector2(-999, -999) },
    uDpr: { value: 1 },
    uCell: { value: CELL },
    uFadeCellY: { value: 50 },
    uStageHalfW: { value: 60 },
    uStageHalfH: { value: 55 },
    uLight: { value: 0 },
    uBeat: { value: 0 },
    uBeatProg: { value: 0 },
    uFlash: { value: 0 },
    uPointerAlpha: { value: 0 },
    uDockY: { value: 80 },
    uBusY: { value: 92 },
    uPipsY: { value: 68 },
    uBg: { value: new THREE.Vector3() },
    uInk: { value: new THREE.Vector3(1, 1, 1) },
    uAccent: { value: new THREE.Vector3() },
    uSurface: { value: new THREE.Vector3() },
    uAgentX: { value: new Array(N).fill(0) },
    uCol: { value: Array.from({ length: N }, () => new THREE.Vector3()) },
    uAct: { value: new Array(N).fill(0) },
    uPacket: { value: new Array(N).fill(-1) },
    uTapRipple: { value: Array.from({ length: MAX_TAP_RIPPLES }, () => new THREE.Vector4(0, 0, -1, 14)) },
    uSpark: { value: Array.from({ length: MAX_SPARKS }, () => new THREE.Vector4(0, 0, 0, 8)) },
  };
  const material = new THREE.ShaderMaterial({
    uniforms,
    vertexShader: FIELD_VERT,
    fragmentShader: FIELD_FRAG,
    depthTest: false,
    depthWrite: false,
  });
  const mesh = new THREE.Mesh(geometry, material);
  mesh.frustumCulled = false;
  mesh.renderOrder = 0;
  return mesh;
}

// Pixel-framed viewfinder quad displaying the animated 56x26 pixel-art vignette with Bayer-dither wipe.
function makeVignetteQuad(texture) {
  const material = new THREE.ShaderMaterial({
    uniforms: {
      uW: { value: SCENE_W * CELL },
      uH: { value: SCENE_H * CELL },
      uCell: { value: CELL },
      uDpr: { value: 1 },
      uReveal: { value: 1 },
      uLight: { value: 0 },
      uSurface: { value: new THREE.Vector3() },
      uInk: { value: new THREE.Vector3(1, 1, 1) },
      uAccent: { value: new THREE.Vector3() },
      uTex: { value: texture },
    },
    vertexShader: /* glsl */ `
      uniform float uW, uH;
      varying vec2 vUv;
      varying vec2 vP;
      void main() {
        vUv = uv;
        vP = position.xy * vec2(uW, uH);
        gl_Position = projectionMatrix * modelViewMatrix * vec4(vP, 0.0, 1.0);
      }
    `,
    fragmentShader: PIXEL_GLSL + /* glsl */ `
      uniform float uW, uH, uCell, uDpr, uReveal, uLight;
      uniform vec3 uSurface, uInk, uAccent;
      uniform sampler2D uTex;
      varying vec2 vUv;
      varying vec2 vP;

      void main() {
        vec2 sc = floor(gl_FragCoord.xy / (uDpr * uCell));
        float b = bayer4(sc);
        vec2 pCell = floor(vP / uCell + 0.5);
        float hw = floor(uW / (2.0 * uCell));
        float hh = floor(uH / (2.0 * uCell));

        vec2 a = abs(pCell);
        bool outside = a.x > hw || a.y > hh || (a.x + a.y > hw + hh - 2.0);
        if (outside) discard;

        vec3 col = uSurface;
        bool isBorder = (a.x >= hw - 0.5) || (a.y >= hh - 0.5) || (a.x + a.y >= hw + hh - 2.5);
        bool isCorner = (a.x >= hw - 3.5 && a.y >= hh - 3.5);
        if (isBorder) {
          col = mix(col, isCorner ? uAccent : uInk, isCorner ? 0.85 : mix(0.18, 0.16, uLight));
        } else {
          if (pCell.y >= hh - 1.5) col = mix(col, vec3(1.0), mix(0.05, 0.55, uLight));
          float wipe = clamp(uReveal * 1.35 - vUv.x * 0.35, 0.0, 1.0);
          vec4 sprite = texture2D(uTex, vUv);
          if (sprite.a > 0.5 && wipe > b) {
            col = sprite.rgb;
          }
        }
        gl_FragColor = vec4(col, 1.0);
      }
    `,
    transparent: true,
    depthTest: false,
    depthWrite: false,
  });
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), material);
  mesh.frustumCulled = false;
  mesh.renderOrder = 6;
  return mesh;
}

// Live typewriter + backspace text quad (no opacity cutoff between beats so the cursor hands off seamlessly!).
function makeTextQuad(texture) {
  const material = new THREE.ShaderMaterial({
    uniforms: {
      uW: { value: 360 },
      uH: { value: 120 },
      uTex: { value: texture },
    },
    vertexShader: /* glsl */ `
      uniform float uW, uH;
      varying vec2 vUv;
      void main() {
        vUv = uv;
        vec2 p = position.xy * vec2(uW, uH);
        gl_Position = projectionMatrix * modelViewMatrix * vec4(p, 0.0, 1.0);
      }
    `,
    fragmentShader: /* glsl */ `
      uniform sampler2D uTex;
      varying vec2 vUv;
      void main() {
        vec4 tex = texture2D(uTex, vUv);
        if (tex.a < 0.01) discard;
        gl_FragColor = tex;
      }
    `,
    transparent: true,
    depthTest: false,
    depthWrite: false,
  });
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), material);
  mesh.frustumCulled = false;
  mesh.renderOrder = 8;
  return mesh;
}

// Crisp pixel-bevel keycap tile carrying a 24x24 NearestFilter agent sprite.
function makeTile(color) {
  const material = new THREE.ShaderMaterial({
    uniforms: {
      uSize: { value: 36 },
      uHalfCells: { value: 6 },
      uCell: { value: CELL },
      uDpr: { value: 1 },
      uAct: { value: 0 },
      uPress: { value: 0 },
      uLight: { value: 0 },
      uColor: { value: hex(color) },
      uInk: { value: new THREE.Vector3(1, 1, 1) },
      uSurface: { value: new THREE.Vector3() },
      uLogo: { value: null },
    },
    vertexShader: /* glsl */ `
      uniform float uSize;
      varying vec2 vP;
      void main() {
        vP = position.xy * uSize * ${TILE_SPAN.toFixed(2)};
        gl_Position = projectionMatrix * modelViewMatrix * vec4(vP, 0.0, 1.0);
      }
    `,
    fragmentShader: PIXEL_GLSL + /* glsl */ `
      uniform float uSize, uHalfCells, uCell, uDpr, uAct, uPress, uLight;
      uniform vec3 uColor, uInk, uSurface;
      uniform sampler2D uLogo;
      varying vec2 vP;

      void main() {
        vec2 pCell = floor(vP / uCell + 0.5);
        vec2 sc = floor(gl_FragCoord.xy / (uDpr * uCell));
        float b = bayer4(sc);

        float yShift = uPress > 0.5 ? 1.0 : (uAct > 0.55 ? -1.0 : 0.0);
        vec2 q = pCell + vec2(0.0, yShift);
        float h = uHalfCells;
        float d = sdPixelBox(q, h, 2.0);
        float shadowD = sdPixelBox(pCell + vec2(0.0, 1.0), h, 2.0);

        if (d > 0.0) {
          if (uPress < 0.5 && shadowD <= 0.0) {
            gl_FragColor = vec4(vec3(0.0), mix(0.45, 0.14, uLight));
            return;
          }
          float aura = exp(-d / 3.2) * smoothstep(h * 0.85, 0.3, d) * uAct * mix(0.65, 0.48, uLight);
          if (aura > b) {
            float a = mix(0.46, 0.30, uLight);
            gl_FragColor = vec4(uColor * a, a);
            return;
          }
          discard;
        }

        vec3 col = uSurface;
        if (q.y >= h - 1.5 && abs(q.x) <= h - 2.5) {
          col = mix(col, vec3(1.0), mix(0.08, 0.65, uLight));
        }
        if (q.y <= -h + 1.5 && abs(q.x) <= h - 2.5) {
          col = mix(col, vec3(0.0), mix(0.25, 0.06, uLight));
        }
        if (d > -1.05) {
          col = mix(col, mix(uInk, uColor, uAct), 0.18 + 0.76 * uAct);
        }

        float logoSpan = (h * 2.0 - 3.5) * uCell;
        vec2 luv = (vP + vec2(0.0, yShift * uCell)) / logoSpan + 0.5;
        vec4 logo = texture2D(uLogo, clamp(luv, 0.0, 1.0));
        if (luv.x >= 0.0 && luv.x <= 1.0 && luv.y >= 0.0 && luv.y <= 1.0 && logo.a > 0.5) {
          vec3 logoCol = mix(uInk, logo.rgb, uAct);
          col = mix(col, logoCol, mix(0.72, 1.0, uAct));
        }

        gl_FragColor = vec4(col, 1.0);
      }
    `,
    transparent: true,
    depthTest: false,
    depthWrite: false,
  });
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), material);
  mesh.frustumCulled = false;
  mesh.renderOrder = 10;
  return mesh;
}

export function createScene({ agents, accent, onHaptic }) {
  const scene = new THREE.Scene();
  const camera = new THREE.OrthographicCamera(-1, 1, 1, -1, -10, 10);

  const vignette = createPixelVignette();
  const typewriter = createTypewriterCard();
  const field = makeField();
  const vignetteQuad = makeVignetteQuad(vignette.texture);
  const textQuad = makeTextQuad(typewriter.texture);
  const tiles = agents.map((a) => makeTile(a.color));
  scene.add(field, vignetteQuad, textQuad, ...tiles);

  const fu = field.material.uniforms;
  const accentColor = hex(accent);
  const colors = agents.map((a) => hex(a.color));
  fu.uAccent.value.copy(accentColor);
  colors.forEach((c, i) => fu.uCol.value[i].copy(c));

  let currentLang = "zh";

  const layout = {
    width: 1,
    height: 1,
    cell: CELL,
    stageTop: 80,
    stageBottom: 460,
    tileHalfCells: 6,
    tileCenters: agents.map(() => new THREE.Vector2()),
    vignetteCenter: new THREE.Vector2(),
    textCenter: new THREE.Vector2(),
    dockY: 380,
  };

  let timeOffset = 0;
  const userAct = new Array(N).fill(0);
  const userPress = new Array(N).fill(0);
  const userPacket = new Array(N).fill(-1);
  let beatFlash = 0;

  const tapRipples = Array.from({ length: MAX_TAP_RIPPLES }, () => ({ x: 0, y: 0, p: -1, maxR: 15 }));
  let nextTapRipple = 0;
  const sparks = Array.from({ length: MAX_SPARKS }, () => ({ x: 0, y: 0, vx: 0, vy: 0, life: 0, maxLife: 1, colorIdx: 8 }));
  let nextSpark = 0;

  let pointerDown = false;
  let downX = 0;
  let downY = 0;
  let swiped = false;
  let pointerCellX = -999;
  let pointerCellY = -999;
  let pointerAlpha = 0;
  let trailAcc = 0;
  let lastStrum = new Array(N).fill(-10);
  let lastClock = 0;

  let rngState = 0x9e3779b9;
  const rand = () => {
    rngState ^= rngState << 13;
    rngState ^= rngState >>> 17;
    rngState ^= rngState << 5;
    return ((rngState >>> 0) % 1000000) / 1000000;
  };

  function spawnSparks(cx, cy, count, colorIdx, speed = 13) {
    for (let k = 0; k < count; k++) {
      const s = sparks[nextSpark];
      nextSpark = (nextSpark + 1) % MAX_SPARKS;
      const a = rand() * Math.PI * 2;
      const v = speed * (0.4 + rand() * 0.75);
      s.x = cx + (rand() - 0.5) * 4;
      s.y = cy + (rand() - 0.5) * 4;
      s.vx = Math.cos(a) * v;
      s.vy = Math.sin(a) * v;
      s.maxLife = 0.28 + rand() * 0.25;
      s.life = s.maxLife;
      s.colorIdx = colorIdx;
    }
  }

  function screenToCell(x, y) {
    return {
      x: Math.floor(x / layout.cell),
      y: Math.floor((layout.height - y) / layout.cell),
    };
  }

  function jumpBeat(delta) {
    const curBeat = Math.floor(wrap(lastClock + timeOffset) / BEAT_SEC);
    const targetBeat = ((curBeat + delta) % BEAT_COUNT + BEAT_COUNT) % BEAT_COUNT;
    const targetLoopT = targetBeat * BEAT_SEC + 0.02;
    timeOffset = wrap(targetLoopT - lastClock);
    beatFlash = 1.0;
    const vc = screenToCell(layout.vignetteCenter.x, layout.vignetteCenter.y);
    spawnSparks(vc.x, vc.y, 10, 8, 16);
    onHaptic && onHaptic("light");
  }

  function triggerAgent(index, pressed) {
    userAct[index] = 1.0;
    if (pressed) userPress[index] = 0.14;
    userPacket[index] = 0.0;
    const tc = screenToCell(layout.tileCenters[index].x, layout.tileCenters[index].y);
    spawnSparks(tc.x, tc.y, pressed ? 6 : 3, index, pressed ? 14 : 9);
    onHaptic && onHaptic(pressed ? "light" : "selection");
  }

  function triggerTapRipple(x, y) {
    const c = screenToCell(x, y);
    const r = tapRipples[nextTapRipple];
    nextTapRipple = (nextTapRipple + 1) % MAX_TAP_RIPPLES;
    r.x = c.x;
    r.y = c.y;
    r.p = 0.0;
    r.maxR = 14 + Math.floor(rand() * 5);
    spawnSparks(c.x, c.y, 4, 8, 10);
  }

  function hitAgent(x, y) {
    const r = layout.tileHalfCells * layout.cell + 5;
    for (let i = 0; i < N; i++) {
      const tc = layout.tileCenters[i];
      if (Math.abs(x - tc.x) <= r && Math.abs(y - tc.y) <= r) return i;
    }
    return -1;
  }

  function onPointer(phase, x, y) {
    const c = screenToCell(x, y);
    if (phase === "down") {
      pointerDown = true;
      downX = x;
      downY = y;
      swiped = false;
      pointerCellX = c.x;
      pointerCellY = c.y;
      pointerAlpha = 1.0;
      const agent = hitAgent(x, y);
      if (agent >= 0) {
        lastStrum[agent] = lastClock;
        triggerAgent(agent, true);
        swiped = true;
      }
      return;
    }
    if (phase === "move") {
      const dist = Math.hypot(c.x - pointerCellX, c.y - pointerCellY);
      pointerDown = true;
      pointerCellX = c.x;
      pointerCellY = c.y;
      pointerAlpha = 1.0;
      trailAcc += dist;
      if (trailAcc >= 3.0) {
        trailAcc = 0;
        spawnSparks(c.x, c.y, 1, 8, 5);
      }
      const agent = hitAgent(x, y);
      if (agent >= 0 && lastClock - lastStrum[agent] > 0.35) {
        lastStrum[agent] = lastClock;
        triggerAgent(agent, false);
        swiped = true;
        return;
      }
      if (!swiped && Math.abs(x - downX) > 42 && Math.abs(x - downX) > Math.abs(y - downY) * 1.2) {
        swiped = true;
        jumpBeat(x < downX ? 1 : -1);
      }
      return;
    }
    if (phase === "up" || phase === "cancel") {
      pointerDown = false;
      if (phase === "up" && !swiped && Math.hypot(x - downX, y - downY) < 18) {
        if (y < layout.dockY - layout.tileHalfCells * layout.cell - 6) {
          jumpBeat(1);
        }
        triggerTapRipple(x, y);
      }
    }
  }

  function setLayout(width, height, stage, platform) {
    const top = stage && Number.isFinite(stage.top) ? stage.top : height * 0.11;
    const bottom = stage && Number.isFinite(stage.bottom) ? stage.bottom : height * 0.57;
    const stageH = Math.max(210, bottom - top);
    const compact = stageH < 285;
    const desktop = (platform === "mac" && width >= 540 && stageH >= 300) || (width >= 680 && stageH >= 320);

    camera.left = -width / 2;
    camera.right = width / 2;
    camera.top = height / 2;
    camera.bottom = -height / 2;
    camera.updateProjectionMatrix();

    layout.width = width;
    layout.height = height;
    layout.stageTop = top;
    layout.stageBottom = bottom;

    let cell = CELL;
    let tileHalfCells;
    let tilePx;
    let dockGap;
    let dockTotalW;
    let vigW;
    let vigH;
    let textW;
    let textH;
    let gap1;
    let gap2;
    let gap3;
    let busOffset;

    if (desktop) {
      // Responsive desktop scaling: fill the upper-center desktop canvas proportionally
      // (while leaving the native login pill column below at its fixed 368px width).
      const scaleH = (stageH - 36) / 326;
      const scaleW = Math.min(width - 96, 1280) / 680;
      const scale = Math.max(1.08, Math.min(1.85, Math.min(scaleH, scaleW)));

      cell = scale >= 1.24 ? 4 : 3;
      tileHalfCells = cell === 4 ? (scale >= 1.48 ? 7 : 6) : 7;
      tilePx = tileHalfCells * 2 * cell;

      // Pixel viewfinder leads the composition as the centerpiece animation
      const vigScale = Math.min(1.92, scale * 1.06);
      const rawVigW = Math.min(width - 96, 184 * vigScale);
      const vigHalfCellsW = Math.max(26, Math.round(rawVigW / (2 * cell)));
      vigW = vigHalfCellsW * 2 * cell;
      const vigHalfCellsH = Math.max(12, Math.round((vigW * SCENE_H / SCENE_W) / (2 * cell)));
      vigH = vigHalfCellsH * 2 * cell;

      // Crisp 2x HiDPI typewriter typography scaled harmoniously for desktop viewports
      textW = Math.min(width - 64, Math.round(368 * scale));
      textH = Math.round((textW * CARD_H) / CARD_W);

      const desiredDockGap = Math.round(10 * scale);
      const maxDockGap = Math.floor((width - 96 - N * tilePx) / (N - 1));
      dockGap = Math.max(6, Math.min(20, Math.min(desiredDockGap, maxDockGap)));
      dockTotalW = N * tilePx + (N - 1) * dockGap;

      gap1 = Math.round(14 * scale);
      gap2 = Math.round(22 * scale);
      gap3 = Math.round(18 * scale);

      // Fit guard: maintain comfortable breathing room below the top bar and above the sign-in tagline.
      const pipH = cell * 2;
      const availH = stageH - 32;
      const rawStack = vigH + gap1 + textH + gap2 + tilePx + gap3 + pipH;
      if (rawStack > availH) {
        const shrink = availH / rawStack;
        const nextVigHalfW = Math.max(24, Math.floor(vigHalfCellsW * shrink));
        vigW = nextVigHalfW * 2 * cell;
        const nextVigHalfH = Math.max(11, Math.round((vigW * SCENE_H / SCENE_W) / (2 * cell)));
        vigH = nextVigHalfH * 2 * cell;
        textW = Math.max(320, Math.round(textW * shrink));
        textH = Math.round((textW * CARD_H) / CARD_W);
        gap1 = Math.max(10, Math.round(gap1 * shrink));
        gap2 = Math.max(16, Math.round(gap2 * shrink));
        gap3 = Math.max(12, Math.round(gap3 * shrink));
      }
      busOffset = Math.max(cell * 3, Math.round(gap2 * 0.56));
    } else {
      tileHalfCells = width >= 375 ? 6 : 5;
      tilePx = tileHalfCells * 2 * cell;
      dockGap = Math.min(8, Math.max(4, Math.floor((width - 36 - N * tilePx) / (N - 1))));
      dockTotalW = N * tilePx + (N - 1) * dockGap;

      vigW = Math.round((compact ? 156 : 180) / cell) * cell;
      vigH = Math.round((vigW * SCENE_H) / SCENE_W / cell) * cell;
      textW = Math.min(width - 16, compact ? 328 : 370);
      textH = Math.round((textW * CARD_H) / CARD_W);
      gap1 = compact ? 10 : 15;
      gap2 = compact ? 16 : 22;
      gap3 = compact ? 15 : 20;
      busOffset = compact ? 10 : 14;
    }

    const dockStartX = (width - dockTotalW) / 2 + tilePx / 2;
    const totalStack = vigH + gap1 + textH + gap2 + tilePx + gap3 + cell * 2;
    const startY = top + Math.max(6, (stageH - totalStack) * (desktop ? 0.50 : 0.48));

    const vigY = Math.round((startY + vigH / 2) / cell) * cell;
    const textY = Math.round(startY + vigH + gap1 + textH / 2);
    const dockY = Math.round((startY + vigH + gap1 + textH + gap2 + tilePx / 2) / cell) * cell;
    const busY = Math.round((dockY - tilePx / 2 - busOffset) / cell) * cell;
    const pipsY = Math.round((dockY + tilePx / 2 + gap3) / cell) * cell;

    layout.cell = cell;
    layout.tileHalfCells = tileHalfCells;
    layout.vignetteCenter.set(width / 2, vigY);
    layout.textCenter.set(width / 2, textY);
    layout.dockY = dockY;

    const toWorldY = (sy) => height / 2 - sy;
    const toCellY = (sy) => Math.round((height - sy) / cell);

    vignetteQuad.position.set(0, toWorldY(vigY), 0);
    vignetteQuad.material.uniforms.uW.value = vigW;
    vignetteQuad.material.uniforms.uH.value = vigH;
    vignetteQuad.material.uniforms.uCell.value = cell;

    textQuad.position.set(0, toWorldY(textY), 0);
    textQuad.material.uniforms.uW.value = textW;
    textQuad.material.uniforms.uH.value = textH;

    for (let i = 0; i < N; i++) {
      const sx = Math.round((dockStartX + i * (tilePx + dockGap)) / cell) * cell;
      layout.tileCenters[i].set(sx, dockY);
      tiles[i].position.set(sx - width / 2, toWorldY(dockY), 0);
      tiles[i].material.uniforms.uSize.value = tilePx;
      tiles[i].material.uniforms.uHalfCells.value = tileHalfCells;
      tiles[i].material.uniforms.uCell.value = cell;
      fu.uAgentX.value[i] = Math.round(sx / cell);
    }

    const fieldHalfW = desktop
      ? Math.min(width / 2, Math.max(textW * 0.82, width * 0.44))
      : width / 2;

    fu.uCell.value = cell;
    fu.uCenterCell.value.set(Math.round(width / 2 / cell), toCellY((top + bottom) / 2));
    fu.uVignetteCell.value.set(Math.round(width / 2 / cell), toCellY(vigY));
    fu.uFadeCellY.value = Math.round((height - bottom) / cell);
    fu.uStageHalfW.value = Math.round(fieldHalfW / cell);
    fu.uStageHalfH.value = Math.round(stageH / 2 / cell);
    fu.uDockY.value = toCellY(dockY - tilePx / 2);
    fu.uBusY.value = toCellY(busY);
    fu.uPipsY.value = toCellY(pipsY);
  }

  function setTheme({ light, lang, bg, ink, muted, surface }) {
    currentLang = lang === "en" ? "en" : "zh";
    fu.uLight.value = light ? 1 : 0;
    fu.uBg.value.copy(rgb(bg));
    fu.uInk.value.copy(rgb(ink));
    fu.uSurface.value.copy(rgb(surface));

    const vu = vignetteQuad.material.uniforms;
    vu.uLight.value = light ? 1 : 0;
    vu.uSurface.value.copy(rgb(surface));
    vu.uInk.value.copy(rgb(ink));
    vu.uAccent.value.copy(accentColor);

    tiles.forEach((t) => {
      const u = t.material.uniforms;
      u.uLight.value = light ? 1 : 0;
      u.uInk.value.copy(rgb(ink));
      u.uSurface.value.copy(rgb(surface));
    });

    vignette.setTheme({ light, ink, muted, accent, surface });
    typewriter.setTheme({ lang: currentLang, light, ink, muted, accent });
  }

  function setLogos(textures) {
    tiles.forEach((t, i) => {
      const old = t.material.uniforms.uLogo.value;
      t.material.uniforms.uLogo.value = textures[i];
      if (old) old.dispose();
    });
  }

  function update(time, dt, pixelRatio) {
    lastClock = time;
    const tau = wrap(time + timeOffset);
    const beatIndex = Math.min(BEAT_COUNT - 1, Math.floor(tau / BEAT_SEC));
    const localSec = tau - beatIndex * BEAT_SEC;
    const localProg = localSec / BEAT_SEC;

    if (dt > 0) {
      if (!pointerDown) pointerAlpha *= Math.exp(-dt * 4.5);
      beatFlash *= Math.exp(-dt * 4.0);
      for (let i = 0; i < N; i++) {
        userAct[i] *= Math.exp(-dt * 1.6);
        userPress[i] = Math.max(0, userPress[i] - dt);
        if (userPacket[i] >= 0) {
          userPacket[i] += dt / 0.36;
          if (userPacket[i] >= 1) {
            userPacket[i] = -1;
            spawnSparks(fu.uAgentX.value[i], fu.uBusY.value, 3, i, 9);
          }
        }
      }
      for (let k = 0; k < MAX_TAP_RIPPLES; k++) {
        const tr = tapRipples[k];
        if (tr.p >= 0) {
          tr.p += dt / 0.7;
          if (tr.p >= 1) tr.p = -1;
        }
      }
      for (let k = 0; k < MAX_SPARKS; k++) {
        const s = sparks[k];
        if (s.life > 0) {
          s.life = Math.max(0, s.life - dt);
          s.x += s.vx * dt;
          s.y += s.vy * dt;
          s.vx *= Math.exp(-dt * 3.8);
          s.vy *= Math.exp(-dt * 3.8);
        }
      }
    }

    // Update live 56x26 pixel vignette + live character-by-character typewriter/backspace canvas!
    vignette.render(beatIndex, localProg);
    typewriter.render(beatIndex, localSec);

    // Vignette Bayer-wipe envelope (snaps in cleanly as text starts typing, wipes cleanly as backspace finishes).
    const vigIn = smooth(0.0, 0.24, localSec);
    const vigOut = 1.0 - smooth(BEAT_SEC - 0.28, BEAT_SEC, localSec);
    const vu = vignetteQuad.material.uniforms;
    vu.uReveal.value = vigIn * vigOut;
    vu.uDpr.value = pixelRatio;

    const beatDef = BEATS[currentLang][beatIndex];
    const idleFlash = Math.exp(-localSec * 4.5) * 0.65;
    fu.uDpr.value = pixelRatio;
    fu.uBeat.value = beatIndex;
    fu.uBeatProg.value = localProg;
    fu.uFlash.value = Math.min(1, Math.max(beatFlash, idleFlash));
    fu.uPointer.value.set(pointerCellX, pointerCellY);
    fu.uPointerAlpha.value = pointerAlpha;

    for (let i = 0; i < N; i++) {
      let idleAct = 0;
      let idlePacket = -1;
      const posInBeat = beatDef.agents.indexOf(i);
      if (posInBeat >= 0) {
        const delay = beatDef.agents.length > 2 ? posInBeat * 0.24 : posInBeat * 0.45;
        const age = localSec - delay;
        if (age >= 0) {
          idleAct = smooth(0, 0.16, age) * vigOut * (beatDef.agents.length > 2 ? 0.92 : 1.0);
          if (age >= 0.08 && age < 0.44) {
            idlePacket = (age - 0.08) / 0.36;
          }
        }
      }
      const act = Math.min(1, Math.max(idleAct, userAct[i]));
      fu.uAct.value[i] = act;
      fu.uPacket.value[i] = userPacket[i] >= 0 ? userPacket[i] : idlePacket;

      const tileU = tiles[i].material.uniforms;
      tileU.uAct.value = act;
      tileU.uPress.value = userPress[i] > 0 ? 1 : 0;
      tileU.uDpr.value = pixelRatio;
    }

    for (let k = 0; k < MAX_TAP_RIPPLES; k++) {
      const tr = tapRipples[k];
      fu.uTapRipple.value[k].set(tr.x, tr.y, tr.p, tr.maxR);
    }
    for (let k = 0; k < MAX_SPARKS; k++) {
      const s = sparks[k];
      const alpha = s.life > 0 ? clamp01(s.life / s.maxLife) : 0;
      fu.uSpark.value[k].set(Math.floor(s.x + 0.5), Math.floor(s.y + 0.5), alpha, s.colorIdx);
    }
  }

  return { scene, camera, setLayout, setTheme, setLogos, update, onPointer, layout };
}
