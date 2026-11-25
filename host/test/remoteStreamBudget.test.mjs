// The real ScreenHandler streaming loop with a fake screen: how much may be on the way to a client that has not acknowledged.
// Why: frame counts alone do not bound the queue, and sockets hide megabytes (loopback and relay buffers), so on a slow link
// the acks and pings of the connection waited behind seconds of picture data and the phone saw "reconnecting".
//
// Run: node host/test/remoteStreamBudget.test.mjs
import { ScreenHandler } from "../features/remote/handlers/ScreenHandler.js";
import { REMOTE_CONFIG } from "../features/remote/REMOTE_CONFIG.js";

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); } catch (e) { fail++; console.error(`  FAIL ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assertion failed"); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function mkSocket() {
  const handlers = new Map();
  return {
    id: "S1", connected: true,
    on(ev, fn) { handlers.set(ev, fn); },
    fire: (ev, payload) => handlers.get(ev)?.(payload),
  };
}

// A screen whose every frame holds one tile of `tileBytes` bytes. `sentFrames` records what went to the client.
function rig({ tileBytes }) {
  let n = 0;
  const sentFrames = [];
  const tileManager = {
    lastTileChecksums: new Map(),
    commitHashes() {},
    getScreenDimensions: async () => ({ width: 100, height: 100 }),
    detectChangedTilesWithHashes: async () => ({ tiles: [{ tileIndex: n++, imageBuffer: Buffer.alloc(tileBytes) }], currentHashes: [] }),
  };
  const client = { tileManager };
  const resources = { getClient: () => client, updateClientActivity() {}, getStreamingConfig: () => ({ activeInterval: 5, idleInterval: 5, idleThreshold: 5 }) };
  const handler = new ScreenHandler(resources, {});
  const socket = mkSocket();
  const protocol = { emit() {}, sendTiles: ({ tiles, timestamp }) => { sentFrames.push({ ts: timestamp, bytes: tiles.reduce((s, t) => s + t.imageBuffer.length, 0) }); return tiles; } };
  handler.setupScreenHandlers(socket, (fn) => fn, protocol);
  return { socket, client, sentFrames };
}

const BUDGET = REMOTE_CONFIG.webrtc.ackWindowBytes;
const WINDOW = REMOTE_CONFIG.webrtc.ackWindow;

await test("the budget is smaller than a few big frames and the ack timeout covers a slow frame", () => {
  assert(BUDGET > 0 && BUDGET <= 512 * 1024, `ackWindowBytes ${BUDGET}`);
  assert(REMOTE_CONFIG.webrtc.ackTimeoutMs >= 5000, `ackTimeoutMs ${REMOTE_CONFIG.webrtc.ackTimeoutMs} would reopen the window while a frame is still crossing a slow link`);
});

await test("big frames: with no acknowledgement only one frame goes out (the next would pass the byte budget)", async () => {
  const { socket, sentFrames } = rig({ tileBytes: BUDGET + 1000 });
  await socket.fire("start-streaming");
  await sleep(150);
  socket.fire("stop-streaming");
  assert(sentFrames.length === 1, `${sentFrames.length} frames went out without an ack; expected 1`);
});

await test("small frames: the frame-count window still applies", async () => {
  const { socket, sentFrames } = rig({ tileBytes: 1000 });
  await socket.fire("start-streaming");
  await sleep(150);
  socket.fire("stop-streaming");
  assert(sentFrames.length === WINDOW, `${sentFrames.length} frames went out without an ack; expected ${WINDOW}`);
});

await test("medium frames: sending stops once the unacknowledged bytes reach the budget", async () => {
  const frame = Math.floor(BUDGET / 2) + 1;               // two frames pass the budget, so a third must wait
  const { socket, sentFrames } = rig({ tileBytes: frame });
  await socket.fire("start-streaming");
  await sleep(150);
  socket.fire("stop-streaming");
  const total = sentFrames.reduce((s, f) => s + f.bytes, 0);
  assert(sentFrames.length === 2 && total >= BUDGET, `${sentFrames.length} frames, ${total} bytes without an ack`);
});

await test("an acknowledgement lets the next frame out (the stream keeps moving when the client keeps up)", async () => {
  const { socket, sentFrames } = rig({ tileBytes: BUDGET + 1000 });
  await socket.fire("start-streaming");
  await sleep(100);
  assert(sentFrames.length === 1, "first frame");
  socket.fire("tile-ack", { ts: sentFrames[0].ts });
  await sleep(100);
  assert(sentFrames.length === 2, `after the ack ${sentFrames.length} frames; expected 2`);
  socket.fire("tile-ack", { ts: sentFrames[1].ts });
  await sleep(100);
  socket.fire("stop-streaming");
  assert(sentFrames.length === 3, `after the second ack ${sentFrames.length} frames; expected 3`);
});

await test("an acknowledged frame stops counting: the bytes of an old frame never block a later one", async () => {
  const frame = Math.floor(BUDGET * 0.55);                // two frames are over the budget, one is not
  const { socket, sentFrames } = rig({ tileBytes: frame });
  await socket.fire("start-streaming");
  await sleep(100);
  assert(sentFrames.length === 2, `without an ack ${sentFrames.length} frames; expected 2 (the window)`);
  socket.fire("tile-ack", { ts: sentFrames[0].ts });
  await sleep(100);
  socket.fire("stop-streaming");
  assert(sentFrames.length === 3, `after acking the first frame ${sentFrames.length} frames; expected 3 (one frame of ${frame} bytes is in flight, under the budget)`);
});

await test("stopping and starting again does not leave old bytes counting against the budget", async () => {
  const { socket, client, sentFrames } = rig({ tileBytes: BUDGET + 1000 });
  await socket.fire("start-streaming");
  await sleep(80);
  socket.fire("stop-streaming");
  assert(client.inFlightBytes.size === 0, `inFlightBytes after stop: ${client.inFlightBytes.size}`);
  const before = sentFrames.length;
  await socket.fire("start-streaming");
  await sleep(80);
  socket.fire("stop-streaming");
  assert(sentFrames.length === before + 1, "the restarted stream sends its first frame at once");
});

// ── slow-link adaptation: the picture steps down when acknowledgements come late, and back up when they come quickly ──────────
function adaptRig() {
  const profiles = [];
  const tileManager = {
    lastTileChecksums: new Map(), commitHashes() {}, getScreenDimensions: async () => ({}),
    pickProfile: () => ({ outputScale: 0.4, jpegQuality: 85 }),
    setProfile: (p) => profiles.push(p), setFocusRect() {},
    detectChangedTilesWithHashes: async () => ({ tiles: [], currentHashes: [] }),
  };
  const client = { tileManager };
  const resources = { getClient: () => client, updateClientActivity() {}, getStreamingConfig: () => ({ activeInterval: 5, idleInterval: 5, idleThreshold: 5 }) };
  const handler = new ScreenHandler(resources, {});
  const socket = mkSocket();
  handler.setupScreenHandlers(socket, (fn) => fn, { emit() {}, sendTiles: () => [] });
  socket.fire("set-focus", { rect: null, zoom: 1, viewerWidth: 390, dpr: 3 });
  const ackAfter = (ms) => socket.fire("tile-ack", { ts: Date.now() - ms });
  return { socket, client, profiles, ackAfter };
}
const ADAPT = REMOTE_CONFIG.pipeline.adaptive;
const withCooldown = async (ms, fn) => { const saved = ADAPT.cooldownMs; ADAPT.cooldownMs = ms; try { await fn(); } finally { ADAPT.cooldownMs = saved; } };

await test("a fast link is left alone: the viewer's own picture is used and nothing steps down", async () => {
  await withCooldown(0, () => {
    const { ackAfter, profiles, client } = adaptRig();
    for (let i = 0; i < 40; i++) ackAfter(20);
    assert((client.linkLevel || 0) === 0, `level ${client.linkLevel}`);
    assert(profiles.length === 1 && profiles[0].jpegQuality === 85 && profiles[0].outputScale === 0.4, JSON.stringify(profiles));
  });
});

await test("late acknowledgements step the picture down, one level at a time, never below the last level", async () => {
  await withCooldown(0, () => {
    const { ackAfter, profiles, client } = adaptRig();
    for (let i = 0; i < 30; i++) ackAfter(2000);
    assert(client.linkLevel === ADAPT.levels.length - 1, `level ${client.linkLevel}`);
    const last = profiles.at(-1), lv = ADAPT.levels.at(-1);
    assert(last.jpegQuality === lv.quality, `quality ${last.jpegQuality}`);
    assert(Math.abs(last.outputScale - Math.max(REMOTE_CONFIG.pipeline.minOutputScale, 0.4 * lv.scale)) < 1e-9, `scale ${last.outputScale}`);
    const qualities = profiles.map((p) => p.jpegQuality);
    assert(qualities.every((q, i) => i === 0 || q <= qualities[i - 1]), `not monotonic: ${qualities}`);
  });
});

await test("within the cooldown only one step is taken (a change resends the whole screen)", async () => {
  await withCooldown(60_000, () => {
    const { ackAfter, client } = adaptRig();
    for (let i = 0; i < 30; i++) ackAfter(2000);
    assert(client.linkLevel === 1, `level ${client.linkLevel}; expected exactly one step`);
  });
});

await test("it steps back up only after a run of quick acknowledgements, not after one", async () => {
  await withCooldown(0, () => {
    const { ackAfter, client } = adaptRig();
    for (let i = 0; i < 30; i++) ackAfter(2000);
    const low = client.linkLevel;
    assert(low > 0, "stepped down");
    for (let i = 0; i < 60; i++) ackAfter(10);              // lets the average fall below fastAckMs
    const afterFew = client.linkLevel;
    assert(afterFew < low, `still at ${afterFew} after many quick acks`);
    const { ackAfter: a2, client: c2 } = adaptRig();
    for (let i = 0; i < 30; i++) a2(2000);
    const l2 = c2.linkLevel;
    a2(10);
    assert(c2.linkLevel === l2, "one quick acknowledgement must not step up");
  });
});

await test("with the average already low, the step up comes at the Nth quick acknowledgement, not before", async () => {
  await withCooldown(0, () => {
    const { ackAfter, client } = adaptRig();
    client.linkLevel = 2; client.ackEma = 10; client.linkLevelAt = 0;
    const need = ADAPT.fastFramesToStepUp;
    for (let i = 1; i < need; i++) { ackAfter(10); assert(client.linkLevel === 2, `stepped up after only ${i} quick acknowledgements`); }
    ackAfter(10);
    assert(client.linkLevel === 1, `level ${client.linkLevel} after ${need} quick acknowledgements; expected 1`);
  });
});

await test("an acknowledgement with a timestamp from the future or a non-number never changes the level", async () => {
  await withCooldown(0, () => {
    const { socket, client } = adaptRig();
    socket.fire("tile-ack", { ts: Date.now() + 1e9 });
    socket.fire("tile-ack", { ts: NaN });
    socket.fire("tile-ack", { ts: "1" });
    socket.fire("tile-ack", null);
    assert((client.linkLevel || 0) === 0 && client.ackEma == null, `level ${client.linkLevel}, ema ${client.ackEma}`);
  });
});

await test("explicit Auto quality starts at Ultra HD on a good link, steps down on slow links, and emits stream-quality", async () => {
  await withCooldown(0, () => {
    const emitted = [];
    const profiles = [];
    const tileManager = {
      lastTileChecksums: new Map(), commitHashes() {}, getScreenDimensions: async () => ({}),
      pickProfile: () => ({ outputScale: 0.4, jpegQuality: 85 }),
      setProfile: (p) => profiles.push(p), setFocusRect() {},
      detectChangedTilesWithHashes: async () => ({ tiles: [], currentHashes: [] }),
    };
    const client = { tileManager };
    const resources = { getClient: () => client, updateClientActivity() {}, getStreamingConfig: () => ({ activeInterval: 5, idleInterval: 5, idleThreshold: 5 }) };
    const handler = new ScreenHandler(resources, {});
    const socket = mkSocket();
    handler.setupScreenHandlers(socket, (fn) => fn, { emit: (ev, data) => emitted.push({ ev, data }), sendTiles: () => [] });

    socket.fire("set-focus", { rect: null, zoom: 1, viewerWidth: 400, dpr: 3, quality: "auto" });
    assert(profiles.at(-1).outputScale === 1.0 && profiles.at(-1).jpegQuality === 92, `auto good link should start Ultra HD: ${JSON.stringify(profiles.at(-1))}`);
    assert(emitted.at(-1)?.ev === "stream-quality" && emitted.at(-1).data.tier === "ultra", JSON.stringify(emitted.at(-1)));

    // Simulate slow link -> steps down smoothly to smooth tier.
    for (let i = 0; i < 30; i++) socket.fire("tile-ack", { ts: Date.now() - 2000 });
    assert(emitted.at(-1)?.data.tier === "smooth", `expected smooth under congestion, got ${JSON.stringify(emitted.at(-1))}`);
    assert(profiles.at(-1).outputScale === 0.45 && profiles.at(-1).jpegQuality === 45, JSON.stringify(profiles.at(-1)));

    // Manual override locks clarity and ignores slow acks.
    socket.fire("set-focus", { rect: null, zoom: 1, viewerWidth: 400, dpr: 3, quality: "high" });
    const manualCount = profiles.length;
    assert(profiles.at(-1).outputScale === 0.80 && profiles.at(-1).jpegQuality === 78, JSON.stringify(profiles.at(-1)));
    assert(emitted.at(-1)?.data.mode === "high" && emitted.at(-1)?.data.tier === "high", JSON.stringify(emitted.at(-1)));
    for (let i = 0; i < 20; i++) socket.fire("tile-ack", { ts: Date.now() - 2500 });
    assert(profiles.length === manualCount, "manual quality must never be downgraded by slow acks");

    // Switching back to auto resets to Ultra HD immediately.
    socket.fire("set-focus", { rect: null, zoom: 1, viewerWidth: 400, dpr: 3, quality: "auto" });
    assert(profiles.at(-1).outputScale === 1.0 && profiles.at(-1).jpegQuality === 92, JSON.stringify(profiles.at(-1)));
    assert(emitted.at(-1)?.data.mode === "auto" && emitted.at(-1)?.data.tier === "ultra", JSON.stringify(emitted.at(-1)));
  });
});

await test("fastStart sends Frame 1 at lightweight preview then immediately promotes to Ultra HD on first ack", async () => {
  const emitted = [];
  const profiles = [];
  const sentFrames = [];
  let n = 0;
  const tileManager = {
    lastTileChecksums: new Map(),
    commitHashes() {},
    getScreenDimensions: async () => ({ width: 100, height: 100 }),
    setProfile: (p) => profiles.push(p),
    setFocusRect() {},
    detectChangedTilesWithHashes: async () => ({ tiles: [{ tileIndex: n++, imageBuffer: Buffer.alloc(1000) }], currentHashes: [] }),
  };
  const client = { tileManager };
  const resources = { getClient: () => client, updateClientActivity() {}, getStreamingConfig: () => ({ activeInterval: 5, idleInterval: 5, idleThreshold: 5 }) };
  const handler = new ScreenHandler(resources, {});
  const socket = mkSocket();
  handler.setupScreenHandlers(socket, (fn) => fn, {
    emit: (ev, data) => emitted.push({ ev, data }),
    sendTiles: ({ tiles, timestamp }) => { sentFrames.push({ ts: timestamp, profile: profiles.at(-1) }); return tiles; },
  });

  socket.fire("set-focus", { rect: null, zoom: 1, viewerWidth: 400, dpr: 3, quality: "auto", fastStart: true });
  await socket.fire("start-streaming", { fastStart: true });
  await sleep(30);
  assert(sentFrames.length >= 1, "first fast-start frame sent");
  assert(sentFrames[0].profile.outputScale === 0.45 && sentFrames[0].profile.jpegQuality === 45, `frame 1 should be fast preview: ${JSON.stringify(sentFrames[0].profile)}`);

  // First ack arrives fast -> immediate promotion to Ultra HD with zero cooldown!
  socket.fire("tile-ack", { ts: sentFrames[0].ts });
  assert(profiles.at(-1).outputScale === 1.0 && profiles.at(-1).jpegQuality === 92, `expected immediate Ultra HD promotion, got ${JSON.stringify(profiles.at(-1))}`);
  assert(emitted.at(-1)?.ev === "stream-quality" && emitted.at(-1).data.tier === "ultra", JSON.stringify(emitted.at(-1)));
  socket.fire("stop-streaming");
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
