// Unit tests for the macOS screencapture backend (child process stubbed, real sharp for the decode tests).
// Run: node test/macScreencapture.test.mjs   (from host/)
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import sharp from "sharp";
import { REMOTE_CONFIG } from "../features/remote/REMOTE_CONFIG.js";
import { selectCaptureBackend } from "../features/remote/adapters/captureAdapter.js";
import { createMacCapture, expectedPixelSize, monitorIdentity, resolveDisplayNumber } from "../features/remote/adapters/macScreencapture.js";

let pass = 0, fail = 0;
const test = (name, fn) =>
  Promise.resolve().then(fn)
    .then(() => { pass++; console.log(`  ✓ ${name}`); })
    .catch((e) => { fail++; console.error(`  ✗ ${name}\n    ${e.stack || e.message}`); });
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "eq"}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);

const ROOT = fs.mkdtempSync(path.join(os.tmpdir(), "mac-capture-test-"));
process.on("exit", () => fs.rmSync(ROOT, { recursive: true, force: true }));
const MY_UID = process.getuid();

const CONFIG = {
  ...REMOTE_CONFIG.pipeline.macCapture,
  timeoutMs: 40, killGraceMs: 40, ramDisk: { ...REMOTE_CONFIG.pipeline.macCapture.ramDisk, enabled: false }
};

let nextId = 1;
function mon(w, h, { scale = 2, primary = false, name, x = 0, y = 0 } = {}) {
  const id = nextId++;
  return { id: () => id, name: () => name ?? `Display ${id}`, width: () => w, height: () => h, x: () => x, y: () => y, scaleFactor: () => scale, isPrimary: () => primary };
}
const MAIN = mon(1728, 1117, { primary: true, name: "Built-in" });
const EXT = mon(1920, 1080, { name: "External", x: 1728 });
// 4x2 points at scale 2 = 8x4 pixels, what the stub decode returns.
const TINY = mon(4, 2, { primary: true, name: "Tiny" });
const tinyDecode = async () => ({ buffer: Buffer.alloc(8 * 4 * 4), width: 8, height: 4, channels: 4 });

const leftovers = (tmp) => fs.readdirSync(tmp);

// Fake execFile: behave(call, h) decides what the "child" does and must eventually call call.done(err).
function makeHarness(behave, overrides = {}) {
  const tmp = fs.mkdtempSync(path.join(ROOT, "t-"));
  const h = { tmp, calls: [], kills: [], warns: [], fallbacks: 0, running: 0, maxRunning: 0, clock: { t: 1_000_000 }, dirModes: [], umasks: [], stopping: false, subscribed: [] };
  h.hub = { isShuttingDown: () => h.stopping, subscribe: (fn) => { h.subscribed.push(fn); return () => {}; } };
  const execFile = (binary, args, opts, cb) => {
    h.umaskAtSpawn = h.umasks.at(-1);
    const call = { binary, args, opts, file: args[args.length - 1] };
    h.calls.push(call);
    h.running += 1;
    h.maxRunning = Math.max(h.maxRunning, h.running);
    h.dirModes.push(fs.statSync(path.dirname(call.file)).mode & 0o777);
    call.done = (err) => { h.running -= 1; cb(err); };
    const child = { kill: (sig) => { h.kills.push(sig); call.killed = true; call.onKill?.(); } };
    behave(call, h, child);
    return child;
  };
  h.mc = createMacCapture({
    config: { ...CONFIG, ...(overrides.config || {}) },
    inputFormat: "rgba",
    execFile,
    decode: overrides.decode ?? tinyDecode,
    tmpdir: tmp,
    store: overrides.store ?? null,
    hub: overrides.hub ?? h.hub,
    platform: overrides.platform ?? "darwin",
    uid: overrides.uid ?? MY_UID,
    umask: (mask) => { h.umasks.push(mask); return 0o022; },
    now: () => h.clock.t,
    isEnabled: overrides.isEnabled ?? (() => true),
    envInvalid: overrides.envInvalid ?? false,
    log: { warn: (m) => h.warns.push(m) }
  });
  h.fallback = async () => { h.fallbacks += 1; return { fallback: true }; };
  h.capture = (monitor = TINY, list = [monitor]) => h.mc.capture({ monitor, monitors: () => list, fallback: h.fallback });
  return h;
}
const writeOk = (call) => { fs.writeFileSync(call.file, "image-bytes"); setImmediate(() => call.done(null)); };
const failExit = (call) => setImmediate(() => call.done(Object.assign(new Error(`Command failed: ${call.file}`), { code: 1 })));

console.log("macScreencapture");

await test("D1 expectedPixelSize multiplies points by scaleFactor like TileManager; identity matches MonitorManager", () => {
  eq(expectedPixelSize(MAIN), { width: 3456, height: 2234 });
  eq(expectedPixelSize(mon(1920, 1080, { scale: 1 })), { width: 1920, height: 1080 });
  eq(expectedPixelSize(mon(1000, 1000, { scale: 0 })), { width: 1000, height: 1000 }, "scale 0 means 1");
  eq(monitorIdentity(MAIN), "Built-in|1728x1117|0,0|scale=2");
});

await test("D2 display numbers: primary is 1, the one secondary is 2 whatever the list order", () => {
  eq(resolveDisplayNumber(MAIN, [MAIN, EXT]), 1);
  eq(resolveDisplayNumber(EXT, [MAIN, EXT]), 2);
  eq(resolveDisplayNumber(EXT, [EXT, MAIN]), 2, "a secondary listed first is still not the main display");
  eq(resolveDisplayNumber(MAIN, [EXT, MAIN]), 1);
});

await test("D3 the fresh list decides: a pinned handle that still claims to be primary does not", () => {
  const stale = mon(1728, 1117, { primary: true, name: "Built-in" });
  const fresh = [mon(1728, 1117, { primary: false, name: "Built-in" }), mon(1920, 1080, { primary: true, name: "Now main", x: 1728 })];
  eq(resolveDisplayNumber(stale, fresh), 2, "fresh says secondary");
  eq(resolveDisplayNumber(stale, [mon(1920, 1080, { name: "Other" })]), null, "identity not in the fresh list");
});

await test("D4 refuses a display with a same-size twin and a third display of unknown order (when sizes repeat)", () => {
  const twinA = mon(1920, 1080, { name: "A", x: 1728 });
  const twinB = mon(1920, 1080, { name: "B", x: 3648 });
  eq(resolveDisplayNumber(twinB, [MAIN, twinA, twinB]), null);
  const third = mon(2560, 1440, { name: "C", x: 3648 });
  eq(resolveDisplayNumber(third, [MAIN, EXT, third]), 3, "distinct sizes: the size check guards the order assumption");
});

await test("D5 selectCaptureBackend: only darwin with the backend on leaves the old path", () => {
  eq(selectCaptureBackend({ platform: "darwin", macActive: true }), "macScreencapture");
  eq(selectCaptureBackend({ platform: "darwin", macActive: false }), "nodeScreenshots");
  eq(selectCaptureBackend({ platform: "win32", macActive: true }), "nodeScreenshots");
  eq(selectCaptureBackend({ platform: "linux", macActive: true }), "nodeScreenshots");
});

await test("C1 success: shape, argv (no cursor), unique name in a private dir, file 0600 at decode, nothing left", async () => {
  let modeAtDecode = null;
  let existedAtDecode = false;
  const h = makeHarness(writeOk, { decode: async (file) => { modeAtDecode = fs.statSync(file).mode & 0o777; existedAtDecode = true; return tinyDecode(); } });
  const res = await h.capture();
  eq(Object.keys(res).sort(), ["buffer", "channels", "format", "height", "width"]);
  assert(res.width === 8 && res.height === 4 && res.channels === 4 && res.format === "rgba");
  const c = h.calls[0];
  eq(c.binary, "/usr/sbin/screencapture");
  eq(c.args.slice(0, 6), ["-x", "-r", "-t", "png", "-D", "1"]);
  assert(!c.args.includes("-C"), "cursor not captured");
  assert(/^frame-1-[0-9a-f]{12}\.png$/.test(path.basename(c.file)), path.basename(c.file));
  assert(c.file.startsWith(h.tmp), "inside the temp root");
  eq(h.dirModes, [0o700]);
  assert(existedAtDecode && modeAtDecode === 0o600, `mode ${modeAtDecode?.toString(8)}`);
  eq(leftovers(h.tmp), []);
});

await test("C1b the child is spawned under umask 077 and the previous umask is restored, also when spawning throws", async () => {
  const h = makeHarness(writeOk);
  await h.capture();
  eq(h.umaskAtSpawn, 0o077);
  eq(h.umasks, [0o077, 0o022], "set before, restored after");
  const t = makeHarness(() => { throw new Error("spawn failed"); });
  eq(await t.capture(), { fallback: true });
  eq(t.umasks, [0o077, 0o022], "restored after a throw");
});

await test("C2 timeout: SIGKILL, temp removed, one fallback, failure counted for that display", async () => {
  const h = makeHarness((call) => {
    fs.writeFileSync(call.file, "partial");
    call.onKill = () => setImmediate(() => call.done(Object.assign(new Error("killed"), { killed: true, signal: "SIGKILL" })));
  });
  eq(await h.capture(), { fallback: true });
  eq(h.kills, ["SIGKILL"]);
  eq(h.fallbacks, 1);
  eq(leftovers(h.tmp), []);
  eq(h.mc._state().displays[1].failures, 1);
  assert(h.warns.some((w) => /timed out/.test(w)));
});

await test("C3 a child that ignores SIGKILL does not hang the capture", async () => {
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "x"); });
  const t0 = Date.now();
  eq(await h.capture(), { fallback: true });
  assert(Date.now() - t0 < 1000, "settled by the grace timer");
  eq(leftovers(h.tmp), []);
});

await test("C4 non-zero exit falls back once, no retry in the call, no temp path in the logs", async () => {
  const h = makeHarness(failExit);
  eq(await h.capture(), { fallback: true });
  eq([h.fallbacks, h.calls.length], [1, 1]);
  eq(leftovers(h.tmp), []);
  assert(h.warns.every((w) => !w.includes(h.tmp)));
});

await test("C5 3 failures pause the display; calls fall back without a child; a probe after the cool-down; backoff doubles and caps", async () => {
  const h = makeHarness(failExit);
  for (let i = 0; i < 3; i++) await h.capture();
  eq(h.calls.length, 3);
  const s = () => h.mc._state().displays[1];
  eq(s().backoffMs, 30000);
  await h.capture();
  await h.capture();
  eq(h.calls.length, 3, "paused: no child");
  eq(h.fallbacks, 5, "every call still produced a frame");
  h.clock.t += 30001;
  await h.capture();
  eq(h.calls.length, 4, "one probe after the cool-down");
  eq(s().backoffMs, 60000, "failed probe doubles the pause");
  await h.capture();
  eq(h.calls.length, 4);
  for (const expected of [120000, 240000, 300000, 300000]) {
    h.clock.t += s().backoffMs + 1;
    await h.capture();
    eq(s().backoffMs, expected);
  }
  assert(h.warns.filter((w) => /paused/.test(w)).length >= 2);
});

await test("C6 a success after the cool-down restores normal use and clears the backoff", async () => {
  let ok = false;
  const h = makeHarness((call) => (ok ? writeOk(call) : failExit(call)));
  for (let i = 0; i < 3; i++) await h.capture();
  ok = true;
  h.clock.t += 30001;
  const res = await h.capture();
  assert(res.width === 8, "frame from screencapture");
  eq(h.mc._state().displays[1], { failures: 0, backoffMs: 0, disabledUntil: 0 });
  await h.capture();
  eq(h.calls.length, 5);
});

await test("C7 failures are counted per display: a failing second display does not pause the main one", async () => {
  const main = mon(4, 2, { primary: true, name: "M" });
  const ext = mon(3, 3, { name: "E", x: 4 });
  const list = [main, ext];
  const h = makeHarness((call) => (call.args.includes("2") ? failExit(call) : writeOk(call)));
  for (let i = 0; i < 4; i++) await h.capture(ext, list);
  const res = await h.capture(main, list);
  assert(res.width === 8, "main display still captured");
  assert(h.mc._state().displays[2].disabledUntil > 0 && h.mc._state().displays[1].failures === 0);
});

await test("C8 empty output: no file, zero bytes, empty decode, short buffer all fall back and clean up", async () => {
  const noFile = makeHarness((call) => setImmediate(() => call.done(null)));
  const zero = makeHarness((call) => { fs.writeFileSync(call.file, ""); setImmediate(() => call.done(null)); });
  const emptyDecode = makeHarness(writeOk, { decode: async () => ({ buffer: Buffer.alloc(0), width: 0, height: 0, channels: 4 }) });
  const shortBuffer = makeHarness(writeOk, { decode: async () => ({ buffer: Buffer.alloc(10), width: 8, height: 4, channels: 4 }) });
  const twoChannels = makeHarness(writeOk, { decode: async () => ({ buffer: Buffer.alloc(8 * 4 * 2), width: 8, height: 4, channels: 2 }) });
  const thrown = makeHarness(writeOk, { decode: async () => { throw new Error("Input buffer contains unsupported image format"); } });
  for (const h of [noFile, zero, emptyDecode, shortBuffer, twoChannels, thrown]) {
    eq(await h.capture(), { fallback: true });
    eq(h.mc._state().displays[1].failures, 1);
    eq(leftovers(h.tmp), []);
  }
});

await test("C9 size mismatch: fallback, not a failure; display left alone for the TTL; recovers afterwards (hot-plug)", async () => {
  const h = makeHarness(writeOk);
  const bigger = mon(1728, 1117, { primary: true, name: "Built-in" }); // expects 3456x2234, the stub gives 8x4
  eq(await h.capture(bigger), { fallback: true });
  eq(h.mc._state().displays[1]?.failures ?? 0, 0);
  eq(h.mc._state().unmappable, [monitorIdentity(bigger)]);
  await h.capture(bigger);
  eq(h.calls.length, 1, "inside the TTL: straight to the fallback");
  h.clock.t += CONFIG.unmappableTtlMs + 1;
  const res = await h.capture(bigger, [bigger]);
  eq(h.calls.length, 2, "re-probed after the TTL");
  eq(res, { fallback: true }, "still mismatching: still fallback");
  const okHarness = makeHarness(writeOk);
  const wrong = mon(1728, 1117, { primary: true, name: "Same" });
  await okHarness.capture(wrong);
  okHarness.clock.t += CONFIG.unmappableTtlMs + 1;
  const right = mon(4, 2, { primary: true, name: "Same" });
  const recovered = await okHarness.capture(right);
  assert(recovered.width === 8, "a correct monitor is not poisoned by the old verdict");
});

await test("C9b a verdict is forgotten after its TTL when the same display now captures at the right size", async () => {
  let wrongSize = true;
  const h = makeHarness(writeOk, { decode: async () => (wrongSize ? { buffer: Buffer.alloc(2 * 2 * 4), width: 2, height: 2, channels: 4 } : tinyDecode()) });
  eq(await h.capture(), { fallback: true });
  eq(h.mc._state().unmappable, [monitorIdentity(TINY)]);
  wrongSize = false;
  h.clock.t += CONFIG.unmappableTtlMs + 1;
  const res = await h.capture();
  assert(res.width === 8, "captured again");
  eq(h.mc._state().unmappable, [], "entry removed, not just ignored");
});

await test("C10 unmappable (same-size twin) never spawns the child", async () => {
  const a = mon(1920, 1080, { name: "A", x: 1728 });
  const b = mon(1920, 1080, { name: "B", x: 3648 });
  const h = makeHarness(writeOk);
  eq(await h.capture(b, [MAIN, a, b]), { fallback: true });
  eq(h.calls.length, 0);
});

await test("C11 switched off by config: no child, fallback", async () => {
  const h = makeHarness(writeOk, { isEnabled: () => false });
  eq(await h.capture(), { fallback: true });
  eq(h.calls.length, 0);
});

await test("C12 no pile-up: 6 concurrent callers run one child at a time, two spawns in total", async () => {
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "x"); setTimeout(() => call.done(null), 15); });
  const results = await Promise.all(Array.from({ length: 6 }, () => h.capture()));
  eq(h.maxRunning, 1);
  eq(h.calls.length, 2);
  assert(results[0].buffer !== results[1].buffer && results[1].buffer === results[5].buffer);
  eq(leftovers(h.tmp), []);
});

await test("C13 a failed shared run does not strand later callers; a throwing fallback rejects only its own caller", async () => {
  let n = 0;
  const h = makeHarness((call) => { n += 1; if (n === 1) return setTimeout(() => failExit(call), 10); writeOk(call); });
  const [a, b] = await Promise.all([h.capture(), h.capture()]);
  eq(a, { fallback: true });
  assert(b.width === 8);
  let first = true;
  n = 0;
  const h2 = makeHarness((call) => { n += 1; if (n === 1) return setTimeout(() => failExit(call), 10); writeOk(call); });
  const fallback = async () => { if (first) { first = false; throw new Error("node-screenshots down"); } return { fallback: true }; };
  const run = () => h2.mc.capture({ monitor: TINY, monitors: () => [TINY], fallback });
  const [x, y] = await Promise.allSettled([run(), run()]);
  eq([x.status, y.status], ["rejected", "fulfilled"]);
});

await test("C14 the slow fallback is shared: concurrent callers start one node-screenshots capture, a later call another", async () => {
  const h = makeHarness(failExit);
  for (let i = 0; i < 3; i++) await h.capture(); // pauses the display, so every call below takes the fallback
  let release;
  let started = 0;
  const gate = new Promise((r) => { release = r; });
  const slow = async () => { started += 1; await gate; return { frame: started }; };
  const calls = Array.from({ length: 5 }, () => h.mc.capture({ monitor: TINY, monitors: () => [TINY], fallback: slow }));
  await new Promise((r) => setImmediate(r));
  release();
  const results = await Promise.all(calls);
  eq(started, 1);
  assert(results.every((r) => r === results[0]));
  await h.mc.capture({ monitor: TINY, monitors: () => [TINY], fallback: slow });
  eq(started, 2);
});

// A hand-built baseline TIFF, RGBA at 16 bits per channel (sharp itself can only write 8-bit TIFF).
async function sixteenBit(rgba, w, h) {
  const entries = [[256, 3, 1, w], [257, 3, 1, h], [258, 3, 4, 134], [259, 3, 1, 1], [262, 3, 1, 2], [273, 4, 1, 142], [277, 3, 1, 4], [278, 3, 1, h], [279, 4, 1, rgba.length * 2], [338, 3, 1, 2]];
  const out = Buffer.alloc(142 + rgba.length * 2);
  out.write("II", 0); out.writeUInt16LE(42, 2); out.writeUInt32LE(8, 4); out.writeUInt16LE(entries.length, 8);
  entries.forEach(([tag, type, count, value], i) => {
    const o = 10 + i * 12;
    out.writeUInt16LE(tag, o); out.writeUInt16LE(type, o + 2); out.writeUInt32LE(count, o + 4);
    if (type === 3 && count === 1) out.writeUInt16LE(value, o + 8); else out.writeUInt32LE(value, o + 8);
  });
  for (let i = 0; i < 4; i++) out.writeUInt16LE(16, 134 + i * 2);
  for (let i = 0; i < rgba.length; i++) out.writeUInt16LE(rgba[i] * 257, 142 + i * 2);
  const meta = await sharp(out).metadata();
  assert(meta.depth === "ushort", `precondition: 16-bit TIFF, got ${meta.depth}`);
  return out;
}

await test("C15 real sharp decode: TIFF with and without alpha and a 16-bit TIFF become exact 8-bit RGBA", async () => {
  const w = 5, h = 3;
  const rgba = Buffer.alloc(w * h * 4);
  for (let i = 0; i < w * h; i++) { rgba[i * 4] = i * 10; rgba[i * 4 + 1] = 200 - i; rgba[i * 4 + 2] = i; rgba[i * 4 + 3] = 255; }
  const rgb = Buffer.alloc(w * h * 3);
  for (let i = 0; i < w * h; i++) { rgb[i * 3] = i * 10; rgb[i * 3 + 1] = 200 - i; rgb[i * 3 + 2] = i; }
  const tiffs = [
    await sharp(rgba, { raw: { width: w, height: h, channels: 4 } }).tiff({ compression: "none" }).toBuffer(),
    await sharp(rgb, { raw: { width: w, height: h, channels: 3 } }).tiff({ compression: "none" }).toBuffer(),
    await sixteenBit(rgba, w, h)
  ].filter(Boolean);
  for (const tiff of tiffs) {
    const tmp = fs.mkdtempSync(path.join(ROOT, "t-"));
    const mc = createMacCapture({
      config: CONFIG, inputFormat: "rgba", tmpdir: tmp, store: null,
      execFile: (b, args, o, cb) => { fs.writeFileSync(args.at(-1), tiff); setImmediate(() => cb(null)); return { kill() {} }; },
      log: { warn() {} }
    });
    const only = mon(w, h, { scale: 1, primary: true });
    const res = await mc.capture({ monitor: only, monitors: () => [only], fallback: async () => ({ fallback: true }) });
    assert(!res.fallback, "decoded");
    eq([res.width, res.height, res.channels, res.buffer.length], [w, h, 4, w * h * 4]);
    assert(Buffer.compare(res.buffer, rgba) === 0, "pixels are exactly the input (16-bit scaled back to 8)");
  }
});

await test("C16 stale temp dirs of a killed host are swept; fresh, foreign-owned, plain files and symlinks are kept", async () => {
  const mk = (uid) => makeHarness(writeOk, { uid });
  const h = mk(MY_UID);
  const old = path.join(h.tmp, "vibe9-cap-old");
  const fresh = path.join(h.tmp, "vibe9-cap-fresh");
  const other = path.join(h.tmp, "other-dir");
  const plainFile = path.join(h.tmp, "vibe9-cap-file");
  const link = path.join(h.tmp, "vibe9-cap-link");
  const target = path.join(h.tmp, "link-target");
  for (const d of [old, fresh, other, target]) fs.mkdirSync(d, { mode: 0o700 });
  const open755 = path.join(h.tmp, "vibe9-cap-open");
  fs.mkdirSync(open755, { mode: 0o755 });
  fs.chmodSync(open755, 0o755);
  fs.writeFileSync(path.join(old, "frame.tiff"), "stale");
  fs.writeFileSync(plainFile, "x");
  fs.symlinkSync(target, link);
  const past = new Date(h.clock.t - 10 * 60 * 1000);
  for (const p of [old, other, plainFile, target, open755]) fs.utimesSync(p, past, past);
  fs.utimesSync(fresh, new Date(h.clock.t), new Date(h.clock.t));
  fs.lutimesSync(link, past, past);
  await h.capture();
  eq(leftovers(h.tmp).sort(), ["link-target", "other-dir", "vibe9-cap-file", "vibe9-cap-fresh", "vibe9-cap-link", "vibe9-cap-open"], "a group/world-accessible directory is not ours to remove");
  const foreign = mk(MY_UID + 1);
  const theirs = path.join(foreign.tmp, "vibe9-cap-theirs");
  fs.mkdirSync(theirs);
  fs.utimesSync(theirs, past, past);
  await foreign.capture();
  assert(fs.existsSync(theirs), "a directory owned by someone else is not removed");
});

await test("C17 a throwing monitor lookup falls back and counts; so does a throwing getter", async () => {
  const h = makeHarness(writeOk);
  const res = await h.mc.capture({ monitor: TINY, monitors: () => { throw new Error("enumerate failed"); }, fallback: h.fallback });
  eq(res, { fallback: true });
  eq(h.calls.length, 0);
  eq(h.mc._state().displays[0].failures, 1);
  const bad = { id: () => 9, name: () => { throw new Error("gone"); }, width: () => 1, height: () => 1, x: () => 0, y: () => 0, scaleFactor: () => 1, isPrimary: () => true };
  eq(await h.mc.capture({ monitor: bad, monitors: () => [], fallback: h.fallback }), { fallback: true });
  assert(h.warns.every((w) => !w.includes(h.tmp) && !w.includes("/Users")), "no paths");
});

await test("C18 the fresh monitor list is read on every capture", async () => {
  const h = makeHarness(writeOk);
  let listed = 0;
  const monitors = () => { listed += 1; return [TINY]; };
  await h.mc.capture({ monitor: TINY, monitors, fallback: h.fallback });
  await h.mc.capture({ monitor: TINY, monitors, fallback: h.fallback });
  eq(listed, 2);
});

await test("C19 an unknown VIBE9_MAC_CAPTURE value is logged once at start; a known one is silent", () => {
  const bad = makeHarness(writeOk, { envInvalid: true });
  eq(bad.warns.length, 1);
  assert(/VIBE9_MAC_CAPTURE/.test(bad.warns[0]));
  eq(makeHarness(writeOk).warns, []);
});

await test("C20 production config: absolute binary, 5 s timeout, TIFF for RAM, PNG for disk, 0600, cool-down numbers", () => {
  const c = REMOTE_CONFIG.pipeline.macCapture;
  eq([c.binary, c.timeoutMs, c.imageFormat, c.diskImageFormat, c.frameFileMode], ["/usr/sbin/screencapture", 5000, "tiff", "png", 0o600]);
  eq([c.failureLimit, c.retryInitialMs, c.retryMaxMs, c.unmappableTtlMs], [3, 30000, 300000, 60000]);
  assert(process.env.VIBE9_MAC_CAPTURE ? true : REMOTE_CONFIG.pipeline.macCaptureBackend === "screencapture", "default backend");
});

await test("C21 colour: stored pixel values are kept, an embedded ICC profile is not applied", async () => {
  const w = 2, h = 2;
  const stored = Buffer.from([234, 51, 34, 255, 10, 200, 30, 255, 0, 0, 0, 255, 255, 255, 255, 255]);
  const tiff = await sharp(stored, { raw: { width: w, height: h, channels: 4 } }).withIccProfile("p3").tiff({ compression: "none" }).toBuffer();
  const asStored = await sharp(tiff, { ignoreIcc: true }).ensureAlpha().raw().toBuffer();
  const converted = await sharp(tiff).ensureAlpha().raw().toBuffer();
  assert(Buffer.compare(asStored, converted) !== 0, "precondition: the default decode would change the values");
  const tmp = fs.mkdtempSync(path.join(ROOT, "t-"));
  const mc = createMacCapture({
    config: CONFIG, inputFormat: "rgba", tmpdir: tmp, store: null,
    execFile: (b, args, o, cb) => { fs.writeFileSync(args.at(-1), tiff); setImmediate(() => cb(null)); return { kill() {} }; },
    log: { warn() {} }
  });
  const only = mon(w, h, { scale: 1, primary: true });
  const res = await mc.capture({ monitor: only, monitors: () => [only], fallback: async () => ({ fallback: true }) });
  assert(Buffer.compare(res.buffer, asStored) === 0, "values changed");
});

// ---- with a RAM disk store ---------------------------------------------------------------------------------------
function fakeStore(dir) {
  const s = { leases: 0, done: 0, fail: false };
  s.lease = async () => {
    if (s.fail) throw new Error("unavailable");
    s.leases += 1;
    return { dir, done: () => { s.done += 1; } };
  };
  return s;
}

await test("R1 with a RAM disk: a TIFF in the mount, never in tmp, removed, the lease is returned", async () => {
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  const store = fakeStore(mount);
  const h = makeHarness(writeOk, { store });
  const res = await h.capture();
  assert(res.width === 8);
  eq(path.dirname(h.calls[0].file), mount);
  eq(h.calls[0].args.slice(2, 4), ["-t", "tiff"]);
  assert(/^frame-1-[0-9a-f]{12}\.tiff$/.test(path.basename(h.calls[0].file)));
  eq(fs.readdirSync(mount), []);
  eq(leftovers(h.tmp), []);
  eq([store.leases, store.done], [1, 1]);
});

await test("R2 the lease is returned and the frame removed after a failed capture too; file names never repeat", async () => {
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  const store = fakeStore(mount);
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "partial"); failExit(call); }, { store });
  await h.capture();
  await h.capture();
  eq(fs.readdirSync(mount), []);
  eq([store.leases, store.done], [2, 2]);
  assert(h.calls[0].file !== h.calls[1].file, "unique names");
});

await test("R3 RAM disk unavailable: PNG through a private tmp dir, still works, nothing in the store", async () => {
  const store = fakeStore("/nonexistent");
  store.fail = true;
  const h = makeHarness(writeOk, { store });
  const res = await h.capture();
  assert(res.width === 8);
  eq(h.calls[0].args.slice(2, 4), ["-t", "png"]);
  eq(h.dirModes, [0o700]);
  eq(leftovers(h.tmp), []);
});

await test("R4 a late child after its timeout cannot write into the next capture's file", async () => {
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  const h = makeHarness((call, hh) => {
    if (hh.calls.length === 1) { call.onKill = () => {}; return; }
    writeOk(call);
  }, { store: fakeStore(mount) });
  await h.capture();
  await h.capture();
  assert(h.calls[0].file !== h.calls[1].file, "different files");
});

await test("R6 the frame file is deleted as soon as it is decoded, before the image is even validated", async () => {
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  let existedWhenValidated = null;
  let frameFile = null;
  const decode = async (file) => {
    frameFile = file;
    return { get buffer() { existedWhenValidated ??= fs.existsSync(frameFile); return Buffer.alloc(8 * 4 * 4); }, width: 8, height: 4, channels: 4 };
  };
  const h = makeHarness(writeOk, { store: fakeStore(mount), decode });
  const res = await h.capture();
  assert(res.width === 8);
  eq(existedWhenValidated, false, "pixels in memory, file already gone");
});

await test("R5 host shutting down: a failed capture does not start the 30 s fallback, a new capture is refused, nothing is written", async () => {
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  const h = makeHarness(failExit, { store: fakeStore(mount) });
  h.stopping = true;
  await h.capture().then(() => assert(false, "must reject"), (e) => assert(/shutting down/.test(e.message)));
  eq([h.fallbacks, h.calls.length], [0, 0]);
  eq(fs.readdirSync(mount), []);
  eq(leftovers(h.tmp), [], "no PNG folder either");
});

await test("R5b stopping begins while a capture is failing: no fallback, and the failure is not counted against the display", async () => {
  const h = makeHarness((call, hh) => { hh.stopping = true; failExit(call); });
  await h.capture().then(() => assert(false, "must reject"), (e) => assert(/shutting down/.test(e.message)));
  eq(h.fallbacks, 0);
  eq(h.mc._state().displays[1]?.failures ?? 0, 0);
});

await test("R5c the RAM disk lease refused because the host is stopping does NOT fall through to a PNG file on the real disk", async () => {
  const store = { lease: async () => { throw new Error("host is shutting down"); } };
  const h = makeHarness(writeOk, { store });
  h.stopping = true;
  await h.capture().then(() => assert(false), () => {});
  eq(h.calls.length, 0);
  eq(leftovers(h.tmp), []);
  const h2 = makeHarness(writeOk, { store: { lease: async () => { h2.stopping = true; throw new Error("host is shutting down"); } } });
  await h2.capture().then(() => assert(false), () => {});
  eq([h2.calls.length, leftovers(h2.tmp)], [0, []]);
});

await test("R7 a stop signal kills the running screencapture child FIRST and removes the PNG folder of an in-flight capture", async () => {
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "pixels"); });
  const pending = h.capture();
  await new Promise((r) => setTimeout(r, 15));
  assert(h.subscribed.length === 1, "subscribed to the shutdown hub at the first capture");
  const dirBefore = leftovers(h.tmp);
  eq(dirBefore.length, 1, "the private PNG folder exists while the child runs");
  h.subscribed[0]();
  eq(h.kills, ["SIGKILL"], "child killed");
  eq(leftovers(h.tmp), [], "folder removed at once");
  h.stopping = true;
  await pending.catch(() => {});
});

await test("R7b a capture queued behind a running one does not start its screencapture once the host is stopping", async () => {
  let release;
  const gate = new Promise((r) => { release = r; });
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "x"); gate.then(() => call.done(null)); });
  const first = h.capture();
  await new Promise((r) => setTimeout(r, 10));
  const second = h.capture();
  await new Promise((r) => setTimeout(r, 10));
  h.stopping = true;
  release();
  await first.catch(() => {});
  await second.then(() => {}, () => {});
  eq(h.calls.length, 1, "the follow-up screencapture was never spawned");
  eq(leftovers(h.tmp), []);
});

await test("R8 the VIBE9_MAC_CAPTURE warning is printed on macOS only", () => {
  eq(makeHarness(writeOk, { envInvalid: true, platform: "linux" }).warns, []);
  eq(makeHarness(writeOk, { envInvalid: true, platform: "win32" }).warns, []);
  eq(makeHarness(writeOk, { envInvalid: true, platform: "darwin" }).warns.length, 1);
});

await test("R9 a monitor lookup that keeps throwing logs once, not every frame", async () => {
  const h = makeHarness(writeOk);
  const bad = { id: () => 9, name: () => { throw new Error("gone"); }, width: () => 1, height: () => 1, x: () => 0, y: () => 0, scaleFactor: () => 1, isPrimary: () => true };
  for (let i = 0; i < 6; i++) await h.mc.capture({ monitor: bad, monitors: () => [], fallback: h.fallback });
  eq(h.warns.filter((m) => /screencapture failed/.test(m)).length, 1);
});

await test("R10 the first capture sweeps temp folders of dead hosts in every root and asks the store to sweep its RAM disks, once", async () => {
  let storeSweeps = 0;
  const mount = fs.mkdtempSync(path.join(ROOT, "ram-"));
  const store = { ...fakeStore(mount), sweepStale: async () => { storeSweeps += 1; return 0; } };
  const h = makeHarness(writeOk, { store });
  const old = path.join(h.tmp, "vibe9-cap-old");
  fs.mkdirSync(old, { mode: 0o700 });
  const past = new Date(h.clock.t - 10 * 60 * 1000);
  fs.utimesSync(old, past, past);
  await h.capture();
  await h.capture();
  eq(storeSweeps, 1);
  assert(!fs.existsSync(old), "stale temp folder removed");
  await h.mc.sweepAtStart();
  eq(storeSweeps, 1, "sweepAtStart after a capture does not repeat it");
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
