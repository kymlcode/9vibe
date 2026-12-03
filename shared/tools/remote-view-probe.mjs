// View-only probe for the remote desktop stream of a SANDBOXED host. Run it through run-with-host.mjs:
//   node shared/tools/run-with-host.mjs -- node shared/tools/remote-view-probe.mjs [--duration 20] [--label name] [--json out.json]
//   VIBE9_MAC_CAPTURE=nodescreenshots node shared/tools/run-with-host.mjs -- node shared/tools/remote-view-probe.mjs --duration 100 --first-timeout 200
//   node shared/tools/run-with-host.mjs -- node shared/tools/remote-view-probe.mjs --video hevc [--ack-delay 120] [--quality smooth]
//   (--video needs the capture program: cd host/native/desktop-stream && swift build -c release; --save file keeps the packets,
//   each behind a u32 LE length, for the decoder tests)
// Reports: time to the first screen-dimensions, time to the first tiles-bin-v2, frames/s, bytes/s, tiles per frame,
// and the CPU of the host process (from ps cputime deltas, so it is real CPU use and not ps's lifetime average).
//
// SAFETY: the sandbox host still captures the REAL screen and would move the REAL mouse on an input event. This probe can
// only send the events in VIEW_EVENTS below; send() refuses everything else (no mouse, key, type or scroll events, ever).
import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import { io } from "socket.io-client";

const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf(k); return i > -1 ? argv[i + 1] : d; };
const DURATION_S = Number(opt("--duration", 20));
const FIRST_TIMEOUT_S = Number(opt("--first-timeout", 60));
const CPU_SAMPLE_MS = Number(opt("--cpu-sample-ms", 2000));
const LABEL = opt("--label", "probe");
const JSON_OUT = opt("--json", null);
const VIEWER_WIDTH = Number(opt("--viewer-width", 1200));
const DPR = Number(opt("--dpr", 2));
const VIDEO = opt("--video", null);
// Holds every video-ack back this long, as a distant viewer would.
const ACK_DELAY_MS = Number(opt("--ack-delay", 0));
const QUALITY = opt("--quality", null);
const SAVE = opt("--save", null);

const URL_ = process.env.VIBE_HOST_URL;
const HEAD = process.env.VIBE_HEAD;
const TAIL = process.env.VIBE_TAIL;
if (!URL_ || !HEAD || !TAIL) { console.error("VIBE_HOST_URL / VIBE_HEAD / VIBE_TAIL missing: run this through shared/tools/run-with-host.mjs"); process.exit(2); }
const PORT = Number(new globalThis.URL(URL_).port);

const VIEW_EVENTS = new Set(["device:clientReady", "caps", "get-screen-dimensions", "set-focus", "start-streaming", "tile-ack", "video-ack", "video-key", "stop-streaming"]);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// CPU seconds of a process from `ps -o time=` ([[dd-]hh:]mm:ss.cc), null when it is gone.
function cpuSeconds(pid) {
  const out = spawnSync("ps", ["-o", "time=", "-p", String(pid)], { encoding: "utf8" }).stdout.trim();
  if (!out) return null;
  const [days, rest] = out.includes("-") ? out.split("-") : ["0", out];
  const parts = rest.split(":").map(Number);
  return Number(days) * 86400 + parts.reduce((acc, p) => acc * 60 + p, 0);
}
const rssMb = (pid) => Number(spawnSync("ps", ["-o", "rss=", "-p", String(pid)], { encoding: "utf8" }).stdout.trim() || 0) / 1024;
const listenerPid = () => Number(spawnSync("lsof", ["-nP", "-ti", `TCP:${PORT}`, "-sTCP:LISTEN"], { encoding: "utf8" }).stdout.split("\n")[0]) || null;

// Whole-machine CPU use from `top` (second sample is an interval average), as context for the child processes.
function systemCpuSample() {
  return new Promise((resolve) => {
    const top = spawn("top", ["-l", "2", "-s", "2", "-n", "0"], { stdio: ["ignore", "pipe", "ignore"] });
    let out = "";
    top.stdout.on("data", (d) => { out += d; });
    top.on("close", () => {
      const lines = out.split("\n").filter((l) => l.startsWith("CPU usage"));
      resolve(lines.at(-1) ?? null);
    });
  });
}

const t0 = performance.now();
const since = (t) => Math.round(t - t0);
const events = [];
const device = `probe-${Math.random().toString(16).slice(2, 10)}`;
const socket = io(URL_, {
  transports: ["websocket"], path: "/socket.io", forceNew: true, reconnection: false,
  auth: { deviceId: device, peerId: `${device}:t1`, apiKey: HEAD, connectionMode: "local", keyTail: TAIL }
});
const send = (name, ...args) => {
  if (!VIEW_EVENTS.has(name)) throw new Error(`remote-view-probe refuses to send "${name}"`);
  socket.emit(name, ...args);
};
const batches = [];     // { t, ts, tiles, bytes }
const dimensions = [];  // { t, payload }
const pictures = [];    // { t, seq, key, refinement, width, height, bytes, hostDelayMs }
const qualities = [];   // { atMs, ...payload }
const saved = [];
let videoStopped = null;
let remoteReady = null, approved = null, remoteUnavailable = false, screenError = null;
socket.onAny((name, ...args) => {
  const now = performance.now();
  events.push(name);
  if (name === "remote:ready") remoteReady = now;
  if (name === "remote:unavailable") remoteUnavailable = true;
  if (name === "device:approved") approved = now;
  if (name === "screen-error") screenError = args[0];
  if (name === "screen-dimensions") dimensions.push({ t: now, payload: args[0] });
  if (name === "stream-quality") qualities.push({ atMs: since(now), ...args[0] });
  if (name === "video-stopped") videoStopped = args[0];
  if (name === "video-bin-v1") {
    const buf = Buffer.isBuffer(args[0]) ? args[0] : Buffer.from(args[0]);
    const seq = buf.readUInt32LE(4);
    pictures.push({ t: now, seq, key: (buf[2] & 1) !== 0, refinement: (buf[2] & 2) !== 0, width: buf.readUInt16LE(16), height: buf.readUInt16LE(18), bytes: buf.length, hostDelayMs: buf.readUInt16LE(20) / 10 });
    if (SAVE) { const size = Buffer.alloc(4); size.writeUInt32LE(buf.length, 0); saved.push(size, buf); }
    if (ACK_DELAY_MS > 0) setTimeout(() => { if (socket.connected) send("video-ack", { seq }); }, ACK_DELAY_MS);
    else send("video-ack", { seq });
  }
  if (name === "tiles-bin-v2") {
    const buf = Buffer.isBuffer(args[0]) ? args[0] : Buffer.from(args[0]);
    const tiles = buf.readUInt32LE(0);
    const ts = buf.readDoubleBE(4);
    batches.push({ t: now, ts, tiles, bytes: buf.length });
    send("tile-ack", { ts });
  }
});
socket.on("connect_error", (e) => { console.error("connect_error:", e.message); });

async function until(fn, ms) { const end = performance.now() + ms; while (performance.now() < end) { if (fn()) return true; await sleep(20); } return false; }

if (!(await until(() => socket.connected, 8000))) { console.error("socket did not connect"); process.exit(1); }
send("device:clientReady");
if (!(await until(() => approved && remoteReady, 15000))) {
  console.error(`not admitted or remote desktop not ready (unavailable=${remoteUnavailable}); events: ${events.join(",")}`);
  socket.close();
  process.exit(1);
}
const hostPid = listenerPid();

const tDim = performance.now();
send("get-screen-dimensions");
await until(() => dimensions.length > 0, 150000);
const firstDimMs = dimensions.length ? Math.round(dimensions[0].t - tDim) : null;

// What the web client sends when it opens the viewer: zoom/viewer size/dpr select the adaptive quality tier.
send("set-focus", { rect: null, zoom: 1, viewerWidth: VIEWER_WIDTH, dpr: DPR, ...(QUALITY ? { quality: QUALITY } : {}) });

const cpuSamples = [];
let stopCpu = false;
const cpuLoop = (async () => {
  if (!hostPid) return;
  let prev = { wall: performance.now(), cpu: cpuSeconds(hostPid) };
  while (!stopCpu) {
    await sleep(CPU_SAMPLE_MS);
    const cur = { wall: performance.now(), cpu: cpuSeconds(hostPid) };
    if (prev.cpu !== null && cur.cpu !== null) cpuSamples.push({ atMs: since(cur.wall), cpuPct: Math.round(((cur.cpu - prev.cpu) / ((cur.wall - prev.wall) / 1000)) * 1000) / 10, rssMb: Math.round(rssMb(hostPid)) });
    prev = cur;
  }
})();
const systemCpu = DURATION_S >= 6 ? new Promise((resolve) => setTimeout(() => systemCpuSample().then(resolve), 2000)) : Promise.resolve(null);

const tStart = performance.now();
send("start-streaming", ...(VIDEO ? [{ video: { codecs: [VIDEO], maxFps: 60 } }] : []));
const gotFirst = await until(() => batches.length > 0 || pictures.length > 0, FIRST_TIMEOUT_S * 1000);
const tFirst = gotFirst ? Math.min(batches[0]?.t ?? Infinity, pictures[0]?.t ?? Infinity) : null;
const firstTilesMs = batches.length ? Math.round(batches[0].t - tStart) : null;
// Stream for DURATION_S after start-streaming; with a slow first frame, at least DURATION_S after the first frame.
const slowFirst = gotFirst && tFirst - tStart > DURATION_S * 1000;
const endAt = Math.max(tStart + DURATION_S * 1000, slowFirst ? tFirst + DURATION_S * 1000 : 0);
await sleep(Math.max(0, endAt - performance.now()));
const tEnd = performance.now();
send("stop-streaming");
stopCpu = true;
await cpuLoop;
const sysCpu = await systemCpu;
socket.close();

// A frame is all batches with the same host timestamp.
const frames = new Map();
for (const b of batches) {
  const f = frames.get(b.ts) ?? { t: b.t, tiles: 0, bytes: 0 };
  f.tiles += b.tiles; f.bytes += b.bytes;
  frames.set(b.ts, f);
}
const frameList = [...frames.values()];
const dim = dimensions[0]?.payload;
const round = (v, d = 1) => Math.round(v * 10 ** d) / 10 ** d;
const windowS = (tEnd - tStart) / 1000;
const afterFirst = frameList.slice(1);
const steadyS = frameList.length > 1 ? (frameList.at(-1).t - frameList[0].t) / 1000 : 0;
const cpuValues = cpuSamples.map((s) => s.cpuPct);
const sorted = (values) => [...values].sort((a, b) => a - b);
const quantile = (values, q) => (values.length ? sorted(values)[Math.min(values.length - 1, Math.floor(values.length * q))] : null);
const changed = pictures.filter((p) => !p.refinement);
const videoS = pictures.length > 1 ? (pictures.at(-1).t - pictures[0].t) / 1000 : 0;
const videoReport = VIDEO ? {
  asked: VIDEO, stopped: videoStopped,
  firstPictureMs: pictures.length ? Math.round(pictures[0].t - tStart) : null,
  firstPictureBytes: pictures[0]?.bytes ?? null,
  size: pictures.length ? `${pictures[0].width}x${pictures[0].height}` : null,
  lastSize: pictures.length ? `${pictures.at(-1).width}x${pictures.at(-1).height}` : null,
  pictures: pictures.length, keyFrames: pictures.filter((p) => p.key).length, refinements: pictures.length - changed.length,
  gaps: pictures.slice(1).filter((p, i) => p.seq !== pictures[i].seq + 1).length,
  changedPicturesPerSecond: videoS ? round(changed.length / videoS) : null,
  kbps: videoS ? Math.round((pictures.reduce((sum, p) => sum + p.bytes, 0) * 8) / 1000 / videoS) : null,
  hostDelayMs: { median: quantile(changed.map((p) => p.hostDelayMs), 0.5), p95: quantile(changed.map((p) => p.hostDelayMs), 0.95) },
  quality: qualities
} : null;
if (SAVE) fs.writeFileSync(SAVE, Buffer.concat(saved));
const report = {
  label: LABEL,
  ...(videoReport ? { video: videoReport } : {}),
  captureEnv: process.env.VIBE9_MAC_CAPTURE ?? "(default)",
  screenDimensions: dim ? { width: dim.width, height: dim.height, tileSize: dim.tileWidth, tileCount: dim.tileCount, scaleFactor: dim.scaleFactor, originalWidth: dim.originalWidth, originalHeight: dim.originalHeight } : null,
  firstScreenDimensionsMs: firstDimMs,
  firstTilesBinV2Ms: firstTilesMs,
  streamWindowS: round(windowS),
  frames: frameList.length,
  framesPerSecond: round(frameList.length / windowS, 2),
  steadyFramesPerSecond: steadyS > 0 ? round(afterFirst.length / steadyS, 2) : null,
  totalBytes: batches.reduce((s, b) => s + b.bytes, 0),
  bytesPerSecond: Math.round(batches.reduce((s, b) => s + b.bytes, 0) / windowS),
  firstFrameTiles: frameList[0]?.tiles ?? null,
  firstFrameBytes: frameList[0]?.bytes ?? null,
  tilesPerFrameAfterFirst: afterFirst.length ? { avg: round(afterFirst.reduce((s, f) => s + f.tiles, 0) / afterFirst.length), min: Math.min(...afterFirst.map((f) => f.tiles)), max: Math.max(...afterFirst.map((f) => f.tiles)) } : null,
  bytesPerSecondAfterFirstFrame: steadyS > 0 ? Math.round(afterFirst.reduce((s, f) => s + f.bytes, 0) / steadyS) : null,
  hostCpuPct: cpuValues.length ? { avg: round(cpuValues.reduce((s, v) => s + v, 0) / cpuValues.length), max: Math.max(...cpuValues), samples: cpuSamples } : null,
  systemCpuDuringStream: sysCpu,
  screenError
};
console.log(JSON.stringify(report, null, 2));
if (JSON_OUT) fs.writeFileSync(JSON_OUT, JSON.stringify(report, null, 2));
process.exit(0);
