// Slow-uplink probe: a real sandboxed host talks to the self-hosted backend relay through a rate-limited TCP proxy (the host's
// UPLOAD is the slow direction, like a home connection to a far relay). A Socket.IO client then goes through the relay and
//   1. downloads a file (download:start) and times the ack and the whole transfer,
//   2. while a bigger file downloads, sends a small request every 500 ms and records how long its answer takes (queueing delay).
// Everything stays on this machine; the sandbox removes what it made.
// usage: node shared/tools/relay-slowlink-probe.mjs [--up-kbps 340] [--delay-ms 40] [--small-kb 700] [--big-mb 4] [--json out.json]
import { spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import path from "node:path";
import { io } from "socket.io-client";
import { sealTailFor } from "../../host/lib/tailSeal.js";
import { HEAD, REPO, TAIL, createSandbox } from "./lib/sandbox.mjs";

const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf(k); return i > -1 ? argv[i + 1] : d; };
const UP_BPS = Number(opt("--up-kbps", 340)) * 1024;          // host -> relay (0 = unthrottled)
const DELAY_MS = Number(opt("--delay-ms", 40));               // one way, both directions
const SMALL = Number(opt("--small-kb", 700)) * 1024;
const BIG = Number(opt("--big-mb", 4)) * 1024 * 1024;
const JSON_OUT = opt("--json", null);
const DESKTOP_S = Number(opt("--desktop-s", 0));              // seconds of view-only desktop streaming to measure (0 = skip)
const FLOW = opt("--flow", "1") === "1";                   // download with flow control + acks, like the iOS app
const PORT = 2397;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const now = () => performance.now();

// Rate-limited, delayed pipe. `window` bytes may be in flight; beyond that the source is paused, like a full TCP send window.
function pipeLimited(src, dst, bytesPerSec, delayMs, windowBytes = 128 * 1024) {
  let nextFree = 0;
  let queued = 0;
  src.on("data", (chunk) => {
    const t = now();
    const start = Math.max(t, nextFree);
    const tx = bytesPerSec > 0 ? (chunk.length / bytesPerSec) * 1000 : 0;
    nextFree = start + tx;
    queued += chunk.length;
    if (queued > windowBytes) src.pause();
    setTimeout(() => {
      if (!dst.destroyed) dst.write(chunk);
      queued -= chunk.length;
      if (queued <= windowBytes / 2 && !src.destroyed) src.resume();
    }, Math.max(0, nextFree - t) + delayMs);
  });
  src.on("end", () => setTimeout(() => dst.end(), delayMs + 50));
  src.on("error", () => dst.destroy());
  dst.on("error", () => src.destroy());
  dst.on("close", () => src.destroy());
}

const sb = createSandbox({ port: PORT, backend: true });
let relayProc = null;
let proxy = null;
const sockets = [];
const result = { config: { upKBps: UP_BPS / 1024, delayMs: DELAY_MS, smallBytes: SMALL, bigBytes: BIG } };
try {
  await sb.startBackend();
  sb.startHost();
  if (!(await sb.waitHealthy())) throw new Error(`host not healthy: ${sb.hostLog.slice(-300)}`);
  await sb.publishSession(sb.BACKEND_URL);

  const target = new URL(sb.BACKEND_URL);
  proxy = net.createServer((client) => {
    const up = net.connect(Number(target.port), target.hostname);
    pipeLimited(client, up, UP_BPS, DELAY_MS);     // host -> backend (the slow uplink)
    pipeLimited(up, client, 0, DELAY_MS);          // backend -> host
  });
  await new Promise((r) => proxy.listen(0, "127.0.0.1", r));
  const proxyUrl = `http://127.0.0.1:${proxy.address().port}`;

  const script = `
    const { spawnQuickTunnel } = await import("${path.join(REPO, "host/cli/utils/cloudflared.js")}");
    const r = await spawnQuickTunnel(${PORT});
    console.log("RELAY_UP " + r.tunnelUrl);
    setInterval(() => {}, 1 << 30);`;
  let relayLog = "";
  relayProc = spawn(process.execPath, ["--input-type=module", "-e", script], {
    cwd: path.join(REPO, "host"), detached: true, stdio: ["ignore", "pipe", "pipe"],
    env: { PATH: process.env.PATH, HOME: sb.HOME, USERPROFILE: sb.HOME, TMPDIR: sb.HOME, VIBE9_WORKER_URL: proxyUrl, PORT: String(PORT), NO_COLOR: "1" },
  });
  relayProc.stdout.on("data", (d) => { relayLog += d; });
  relayProc.stderr.on("data", (d) => { relayLog += d; });
  for (let i = 0; i < 200 && !relayLog.includes("RELAY_UP"); i++) await sleep(100);
  for (let i = 0; i < 300 && !sb.stub.hub.presence(HEAD); i++) await sleep(50);
  if (!sb.stub.hub.presence(HEAD)) throw new Error(`relay never came up: ${relayLog.slice(-300)}`);

  const apiCall = async (route, body) => (await fetch(`${sb.URL}${route}`, body ? { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) } : {})).json();
  const events = [];
  const deviceId = `slow-${crypto.randomBytes(6).toString("hex")}`;
  const socket = io(sb.BACKEND_URL, {
    transports: ["websocket"], path: "/socket.io", forceNew: true, reconnection: false,
    extraHeaders: { "x-9vibe-head": HEAD },
    auth: { deviceId, peerId: `${deviceId}:t1`, apiKey: HEAD, connectionMode: "tunnel", keyTailSealed: sealTailFor(TAIL, sb.XRAW) },
  });
  sockets.push(socket);
  const frames = new Map();   // downloadId -> bytes
  const acked = new Map();
  let lastFrameAt = 0;
  socket.onAny((name, ...args) => {
    events.push(name);
    if (name === "file-bin") {
      const b = Buffer.from(args[0]);
      const id = b.readUInt32LE(0);
      frames.set(id, (frames.get(id) || 0) + b.length - 8);
      lastFrameAt = now();
      if (FLOW) {
        // Frames arrive in order on one connection, so the bytes received so far are the contiguous prefix.
        const got = frames.get(id);
        if (got - (acked.get(id) || 0) >= 64 * 1024) { acked.set(id, got); socket.emit("download:ack", { downloadId: id, offset: got }); }
      }
    }
  });
  const until = async (fn, ms) => { const end = Date.now() + ms; while (Date.now() < end) { const hit = fn(); if (hit) return hit; await sleep(20); } return null; };
  if (!(await until(() => socket.connected, 15000))) throw new Error("client never connected");
  socket.emit("caps", { binOut: true });
  socket.emit("device:clientReady");
  await until(() => events.includes("device:pendingApproval"), 15000);
  const list = await apiCall("/api/device/pending");
  const entry = (list.pending || list.devices || []).find?.((p) => p.deviceId === deviceId) || (list.pending || [])[0];
  await apiCall("/api/device/approve", { socketId: entry?.socketId || entry?.id });
  if (!(await until(() => events.includes("device:approved"), 15000))) throw new Error("not approved");
  await sleep(500);

  fs.writeFileSync(path.join(sb.WORKDIR, "small.bin"), crypto.randomBytes(SMALL));
  fs.writeFileSync(path.join(sb.WORKDIR, "big.bin"), crypto.randomBytes(BIG));
  const request = (name, payload, ms = 60000) => new Promise((resolve) => {
    const t0 = now();
    const timer = setTimeout(() => resolve({ timeout: true, ms: now() - t0 }), ms);
    socket.emit(name, payload, (r) => { clearTimeout(timer); resolve({ ...(r || {}), ms: now() - t0 }); });
  });

  // 1. the 700 KB file on its own
  {
    const t0 = now();
    const ack = await request("download:start", { filePath: path.join(sb.WORKDIR, "small.bin"), ...(FLOW ? { flow: true } : {}) });
    const total = ack.size;
    await until(() => (frames.get(ack.downloadId) || 0) >= total, 120000);
    const done = now() - t0;
    result.small = { ackMs: Math.round(ack.ms), totalMs: Math.round(done), bytes: frames.get(ack.downloadId) || 0, kBps: Math.round((total / 1024) / (done / 1000)) };
  }
  await sleep(1500);

  // 2. a big file, and a small request every 500 ms while it flows
  {
    const samples = [];
    let running = true;
    const t0 = now();
    const ack = await request("download:start", { filePath: path.join(sb.WORKDIR, "big.bin"), ...(FLOW ? { flow: true } : {}) });
    const sampler = (async () => {
      while (running) {
        const r = await request("getFiles", { dirPath: sb.WORKDIR }, 30000);
        samples.push(r.timeout ? 30000 : Math.round(r.ms));
        await sleep(500);
      }
    })();
    await until(() => (frames.get(ack.downloadId) || 0) >= ack.size, 180000);
    const done = now() - t0;
    running = false;
    await sampler;
    samples.sort((a, b) => a - b);
    result.big = {
      ackMs: Math.round(ack.ms), totalMs: Math.round(done), kBps: Math.round((ack.size / 1024) / (done / 1000)),
      smallRequestMs: { n: samples.length, median: samples[Math.floor(samples.length / 2)], max: samples[samples.length - 1] },
    };
  }
  // 3. view-only desktop stream (the phone's calls: get-screen-dimensions, set-focus, start-streaming, tile-ack). No input events.
  if (DESKTOP_S > 0) {
    let msgs = 0, bytes = 0, lastTs = 0;
    const frameTs = new Set();
    const onTiles = (buf) => {
      const b = Buffer.from(buf);
      msgs++; bytes += b.length;
      const ts = b.readDoubleBE(4);
      frameTs.add(ts);
      if (ts !== lastTs) { lastTs = ts; socket.emit("tile-ack", { ts }); }
    };
    socket.on("tiles-bin-v2", onTiles);
    socket.emit("get-screen-dimensions");
    socket.emit("set-focus", { rect: null, zoom: 1, viewerWidth: 390, dpr: 3 });
    socket.emit("start-streaming");
    const samples = [];
    const t0 = now();
    while (now() - t0 < DESKTOP_S * 1000) {
      const r = await request("getFiles", { dirPath: sb.WORKDIR }, 30000);
      samples.push(r.timeout ? 30000 : Math.round(r.ms));
      await sleep(500);
    }
    socket.emit("stop-streaming");
    samples.sort((a, b) => a - b);
    const secs = (now() - t0) / 1000;
    result.desktop = {
      seconds: Math.round(secs), messages: msgs, frames: frameTs.size, kBps: Math.round(bytes / 1024 / secs), framesPerSec: +(frameTs.size / secs).toFixed(2),
      smallRequestMs: { n: samples.length, median: samples[Math.floor(samples.length / 2)], max: samples[samples.length - 1] },
    };
  }
  result.connectedAtEnd = socket.connected;
  result.hostBp = (sb.hostLog.match(/\[bp\] .*/g) || []).slice(-1)[0];
} catch (e) {
  result.error = String(e?.stack || e);
} finally {
  for (const s of sockets) s.close();
  if (proxy) proxy.close();
  if (relayProc) { try { process.kill(-relayProc.pid, "SIGKILL"); } catch { /* gone */ } }
  sb.cleanup();
}
const changed = sb.verifyRealHome();
const left = sb.leftovers();
result.sandbox = { realHomeUnchanged: changed.length === 0, removed: !left.dirExists, portFree: !left.portListening };
console.log(JSON.stringify(result, null, 2));
if (JSON_OUT) fs.writeFileSync(JSON_OUT, JSON.stringify(result, null, 2));
process.exit(result.error || changed.length || left.dirExists || left.portListening ? 1 : 0);
