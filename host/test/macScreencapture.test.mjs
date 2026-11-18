// Unit tests for the macOS screencapture backend (child process stubbed, real sharp for the decode test).
// Run: node test/macScreencapture.test.mjs   (from host/)
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import sharp from "sharp";
import { REMOTE_CONFIG } from "../features/remote/REMOTE_CONFIG.js";
import { createMacCapture, expectedPixelSize, resolveDisplayNumber } from "../features/remote/adapters/macScreencapture.js";

let pass = 0, fail = 0;
const test = (name, fn) =>
  Promise.resolve().then(fn)
    .then(() => { pass++; console.log(`  ✓ ${name}`); })
    .catch((e) => { fail++; console.error(`  ✗ ${name}\n    ${e.stack || e.message}`); });
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "eq"}: ${JSON.stringify(a)} !== ${JSON.stringify(b)}`);

const ROOT = fs.mkdtempSync(path.join(os.tmpdir(), "mac-capture-test-"));
process.on("exit", () => fs.rmSync(ROOT, { recursive: true, force: true }));

const CONFIG = {
  binary: "/usr/sbin/screencapture", imageFormat: "tiff", timeoutMs: 40, killGraceMs: 40,
  failureLimit: 3, tempDirPrefix: "vibe9-cap-", staleTempMs: 60000
};

function mon(id, w, h, { scale = 2, primary = false } = {}) {
  return { id: () => id, width: () => w, height: () => h, scaleFactor: () => scale, isPrimary: () => primary };
}
const MAIN = mon(1, 1728, 1117, { primary: true });
const EXT = mon(4, 1920, 1080);

// Fresh private tmp root per case so leftovers are visible.
function newTmp() {
  const dir = fs.mkdtempSync(path.join(ROOT, "t-"));
  return dir;
}
const leftovers = (tmp) => fs.readdirSync(tmp);

// Fake execFile. behave(call) decides what the "child" does; it may write the file and must call cb.
function makeHarness(behave, overrides = {}) {
  const tmp = newTmp();
  const h = { tmp, calls: [], kills: [], warns: [], fallbacks: 0, running: 0, maxRunning: 0, modes: [] };
  const execFile = (binary, args, opts, cb) => {
    const call = { binary, args, opts, file: args[args.length - 1] };
    h.calls.push(call);
    h.running += 1;
    h.maxRunning = Math.max(h.maxRunning, h.running);
    h.modes.push(fs.statSync(path.dirname(call.file)).mode & 0o777);
    const done = (err) => { h.running -= 1; cb(err); };
    const child = { kill: (sig) => { h.kills.push(sig); call.killed = true; call.onKill?.(); } };
    call.done = done;
    behave(call, h, child);
    return child;
  };
  const decode = overrides.decode ?? (async () => ({ buffer: Buffer.alloc(8 * 4 * 4), width: 8, height: 4, channels: 4 }));
  const mc = createMacCapture({
    config: { ...CONFIG, ...(overrides.config || {}) },
    inputFormat: "rgba",
    execFile,
    decode,
    tmpdir: tmp,
    isEnabled: overrides.isEnabled ?? (() => true),
    log: { warn: (m) => h.warns.push(m) }
  });
  h.mc = mc;
  h.fallback = async () => { h.fallbacks += 1; return { fallback: true }; };
  h.capture = (monitor = MAIN, monitors = [MAIN, EXT]) => mc.capture({ monitor, monitors: () => monitors, fallback: h.fallback });
  return h;
}

// Monitor whose pixel size matches the stub decode (8x4).
const TINY = mon(1, 4, 2, { scale: 2, primary: true });
const writeOk = (call) => { fs.writeFileSync(call.file, "tiff-bytes"); setImmediate(() => call.done(null)); };

console.log("macScreencapture");

await test("D1 expectedPixelSize multiplies points by scaleFactor like TileManager", () => {
  eq(expectedPixelSize(MAIN), { width: 3456, height: 2234 });
  eq(expectedPixelSize(EXT), { width: 3840, height: 2160 });
  eq(expectedPixelSize(mon(9, 1920, 1080, { scale: 1 })), { width: 1920, height: 1080 });
  eq(expectedPixelSize(mon(9, 1000, 1000, { scale: 0 })), { width: 1000, height: 1000 }, "scale 0 means 1");
});

await test("D2 display number: primary is 1, unique secondary is list position + 1", () => {
  eq(resolveDisplayNumber(MAIN, () => [MAIN, EXT]), 1);
  eq(resolveDisplayNumber(EXT, () => [MAIN, EXT]), 2);
});

await test("D3 display number: primary wins over list position", () => {
  eq(resolveDisplayNumber(MAIN, () => [EXT, MAIN]), 1);
});

await test("D4 display number: refuses same-size secondaries and unknown monitors", () => {
  const twinA = mon(5, 1920, 1080);
  const twinB = mon(6, 1920, 1080);
  eq(resolveDisplayNumber(twinB, () => [MAIN, twinA, twinB]), null, "ambiguous size");
  eq(resolveDisplayNumber(mon(77, 800, 600), () => [MAIN, EXT]), null, "not in list");
});

await test("C1 success: shape, exact argv (no shell, no cursor), private dir, temp removed", async () => {
  const h = makeHarness(writeOk);
  const res = await h.capture(TINY, [TINY]);
  eq(Object.keys(res).sort(), ["buffer", "channels", "format", "height", "width"]);
  assert(res.width === 8 && res.height === 4 && res.channels === 4 && res.format === "rgba", JSON.stringify({ w: res.width, h: res.height }));
  assert(res.buffer.length === 8 * 4 * 4, "buffer is raw RGBA");
  eq(h.calls.length, 1);
  const c = h.calls[0];
  assert(c.binary === "/usr/sbin/screencapture", "absolute binary");
  eq(c.args.slice(0, 6), ["-x", "-r", "-t", "tiff", "-D", "1"]);
  assert(!c.args.includes("-C"), "cursor not captured");
  assert(c.args.length === 7 && path.isAbsolute(c.file) && c.file.startsWith(h.tmp), "file inside the private root");
  assert(!("shell" in c.opts) || c.opts.shell === false || c.opts.shell === undefined, "no shell");
  eq(h.modes, [0o700], "frame dir is 0700 while the child runs");
  eq(leftovers(h.tmp), [], "temp dir removed");
  eq(h.fallbacks, 0);
});

await test("C2 timeout: child is killed with SIGKILL, temp removed, fallback once, failure counted", async () => {
  const h = makeHarness((call) => {
    fs.writeFileSync(call.file, "partial");
    call.onKill = () => setImmediate(() => call.done(Object.assign(new Error("killed"), { killed: true, signal: "SIGKILL" })));
  });
  const res = await h.capture(TINY, [TINY]);
  eq(res, { fallback: true });
  eq(h.kills, ["SIGKILL"]);
  eq(h.fallbacks, 1);
  eq(leftovers(h.tmp), [], "temp removed after timeout");
  eq(h.mc._state().consecutiveFailures, 1);
  assert(h.warns.some((w) => /timed out/.test(w)), "logged");
});

await test("C3 child that ignores SIGKILL does not hang the capture", async () => {
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "x"); });
  const t0 = Date.now();
  const res = await h.capture(TINY, [TINY]);
  eq(res, { fallback: true });
  assert(Date.now() - t0 < 1000, "settled by the grace timer");
  eq(leftovers(h.tmp), []);
});

await test("C4 non-zero exit falls back once and removes the temp dir", async () => {
  const h = makeHarness((call) => setImmediate(() => call.done(Object.assign(new Error(`Command failed: ${call.file}`), { code: 1 }))));
  const res = await h.capture(TINY, [TINY]);
  eq(res, { fallback: true });
  eq(h.fallbacks, 1);
  eq(h.calls.length, 1, "no retry of screencapture within the call");
  eq(leftovers(h.tmp), []);
  assert(h.warns.every((w) => !w.includes(h.tmp)), "no temp path in logs");
});

await test("C5 repeated failures disable the backend; later calls skip the child", async () => {
  const h = makeHarness((call) => setImmediate(() => call.done(Object.assign(new Error("boom"), { code: 1 }))));
  for (let i = 0; i < 3; i++) await h.capture(TINY, [TINY]);
  eq(h.calls.length, 3);
  eq(h.mc._state().disabled, true);
  assert(!h.mc.isActive(), "inactive");
  await h.capture(TINY, [TINY]);
  await h.capture(TINY, [TINY]);
  eq(h.calls.length, 3, "no more child processes");
  eq(h.fallbacks, 5, "every call still produced a frame via fallback");
  eq(h.warns.filter((w) => /disabled/.test(w)).length, 1, "disable message logged once");
});

await test("C6 a success resets the consecutive failure counter", async () => {
  let n = 0;
  const h = makeHarness((call) => {
    n += 1;
    if (n === 3) return writeOk(call);
    setImmediate(() => call.done(Object.assign(new Error("boom"), { code: 1 })));
  });
  for (let i = 0; i < 5; i++) await h.capture(TINY, [TINY]);
  eq(h.mc._state().consecutiveFailures, 2);
  eq(h.mc._state().disabled, false);
  eq(h.calls.length, 5);
});

await test("C7 empty output: missing file, zero bytes, empty decode all fall back", async () => {
  const noFile = makeHarness((call) => setImmediate(() => call.done(null)));
  eq(await noFile.capture(TINY, [TINY]), { fallback: true });
  const zero = makeHarness((call) => { fs.writeFileSync(call.file, ""); setImmediate(() => call.done(null)); });
  eq(await zero.capture(TINY, [TINY]), { fallback: true });
  const emptyDecode = makeHarness(writeOk, { decode: async () => ({ buffer: Buffer.alloc(0), width: 0, height: 0, channels: 4 }) });
  eq(await emptyDecode.capture(TINY, [TINY]), { fallback: true });
  const shortBuffer = makeHarness(writeOk, { decode: async () => ({ buffer: Buffer.alloc(10), width: 8, height: 4, channels: 4 }) });
  eq(await shortBuffer.capture(TINY, [TINY]), { fallback: true });
  for (const h of [noFile, zero, emptyDecode, shortBuffer]) {
    eq(h.fallbacks, 1);
    eq(h.mc._state().consecutiveFailures, 1);
    eq(leftovers(h.tmp), []);
  }
});

await test("C8 decode error falls back and cleans up", async () => {
  const h = makeHarness(writeOk, { decode: async () => { throw new Error("Input buffer contains unsupported image format"); } });
  eq(await h.capture(TINY, [TINY]), { fallback: true });
  eq(leftovers(h.tmp), []);
});

await test("C9 size mismatch uses the fallback, does not count as failure, and stops trying that display", async () => {
  const h = makeHarness(writeOk);
  // MAIN expects 3456x2234 but the stub image is 8x4.
  eq(await h.capture(MAIN, [MAIN, EXT]), { fallback: true });
  eq(h.mc._state().consecutiveFailures, 0);
  eq(h.mc._state().unmappable, [1]);
  await h.capture(MAIN, [MAIN, EXT]);
  eq(h.calls.length, 1, "second call goes straight to the fallback");
  eq(h.fallbacks, 2);
});

await test("C10 unmappable monitor (same-size twin) never spawns the child", async () => {
  const twinA = mon(5, 1920, 1080);
  const twinB = mon(6, 1920, 1080);
  const h = makeHarness(writeOk);
  eq(await h.capture(twinB, [MAIN, twinA, twinB]), { fallback: true });
  eq(h.calls.length, 0);
});

await test("C11 disabled by config: no child, fallback", async () => {
  const h = makeHarness(writeOk, { isEnabled: () => false });
  eq(await h.capture(TINY, [TINY]), { fallback: true });
  eq(h.calls.length, 0);
});

await test("C12 no pile-up: 6 concurrent callers run at most one child, two spawns in total", async () => {
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "x"); setTimeout(() => call.done(null), 15); });
  const results = await Promise.all(Array.from({ length: 6 }, () => h.capture(TINY, [TINY])));
  eq(h.maxRunning, 1);
  eq(h.calls.length, 2, "one running + one shared follow-up");
  assert(results[0].buffer !== results[1].buffer, "first caller got the in-flight frame, the others a fresher one");
  assert(results[1].buffer === results[5].buffer, "late callers share one follow-up frame");
  eq(leftovers(h.tmp), []);
});

await test("C13 a failed shared run does not strand later callers", async () => {
  let n = 0;
  const h = makeHarness((call) => {
    n += 1;
    if (n === 1) return setTimeout(() => call.done(Object.assign(new Error("x"), { code: 1 })), 10);
    writeOk(call);
  });
  const [a, b] = await Promise.all([h.capture(TINY, [TINY]), h.capture(TINY, [TINY])]);
  eq(a, { fallback: true });
  assert(b.width === 8, "second caller got a real frame");
});

await test("C13b a throwing fallback rejects its caller only, the queued caller still captures", async () => {
  let n = 0;
  const h = makeHarness((call) => {
    n += 1;
    if (n === 1) return setTimeout(() => call.done(Object.assign(new Error("x"), { code: 1 })), 10);
    writeOk(call);
  });
  let failedOnce = false;
  const fallback = async () => { if (!failedOnce) { failedOnce = true; throw new Error("node-screenshots down"); } return { fallback: true }; };
  const first = h.mc.capture({ monitor: TINY, monitors: () => [TINY], fallback });
  const second = h.mc.capture({ monitor: TINY, monitors: () => [TINY], fallback });
  const [a, b] = await Promise.allSettled([first, second]);
  eq(a.status, "rejected");
  eq(b.status, "fulfilled");
  assert(b.value.width === 8, "queued caller got a real frame");
});

await test("C14 real sharp decode: TIFF with and without alpha becomes exact RGBA", async () => {
  const w = 5, h = 3;
  const rgba = Buffer.alloc(w * h * 4);
  for (let i = 0; i < w * h; i++) { rgba[i * 4] = i * 10; rgba[i * 4 + 1] = 200 - i; rgba[i * 4 + 2] = i; rgba[i * 4 + 3] = 255; }
  const tiffRgba = await sharp(rgba, { raw: { width: w, height: h, channels: 4 } }).tiff({ compression: "none" }).toBuffer();
  const rgb = Buffer.alloc(w * h * 3);
  for (let i = 0; i < w * h; i++) { rgb[i * 3] = i * 10; rgb[i * 3 + 1] = 200 - i; rgb[i * 3 + 2] = i; }
  const tiffRgb = await sharp(rgb, { raw: { width: w, height: h, channels: 3 } }).tiff({ compression: "none" }).toBuffer();
  for (const tiff of [tiffRgba, tiffRgb]) {
    const tmp = newTmp();
    const mc = createMacCapture({
      config: CONFIG, inputFormat: "rgba", tmpdir: tmp,
      execFile: (b, args, o, cb) => { fs.writeFileSync(args[args.length - 1], tiff); setImmediate(() => cb(null)); return { kill() {} }; },
      log: { warn() {} }
    });
    const res = await mc.capture({ monitor: mon(1, w, h, { scale: 1, primary: true }), monitors: () => [], fallback: async () => ({ fallback: true }) });
    assert(!res.fallback, "decoded");
    eq([res.width, res.height, res.channels], [w, h, 4]);
    assert(Buffer.compare(res.buffer, rgba) === 0, "pixels are exactly the input RGBA");
    eq(fs.readdirSync(tmp), []);
  }
});

await test("C15 stale private dirs of a killed host are swept, fresh and foreign dirs are kept", async () => {
  const h = makeHarness(writeOk);
  const old = path.join(h.tmp, "vibe9-cap-old");
  const fresh = path.join(h.tmp, "vibe9-cap-fresh");
  const foreign = path.join(h.tmp, "other-dir");
  for (const d of [old, fresh, foreign]) fs.mkdirSync(d);
  fs.writeFileSync(path.join(old, "frame.tiff"), "stale");
  const past = new Date(Date.now() - 10 * 60 * 1000);
  fs.utimesSync(old, past, past);
  fs.utimesSync(foreign, past, past);
  await h.capture(TINY, [TINY]);
  eq(leftovers(h.tmp).sort(), ["other-dir", "vibe9-cap-fresh"]);
});

await test("C16 two monitors on one display number: a waiting caller never gets the other monitor's frame", async () => {
  const other = mon(6, 6, 6, { scale: 1 });
  const main = mon(1, 4, 2, { scale: 2, primary: true });
  const h = makeHarness((call) => { fs.writeFileSync(call.file, "x"); setTimeout(() => call.done(null), 10); });
  const list = [other, main];
  const run = (m) => h.mc.capture({ monitor: m, monitors: () => list, fallback: async () => ({ fallback: m.id() }) });
  const results = await Promise.all([run(other), run(main), run(other)]);
  eq(results[0], { fallback: 6 });
  assert(results[1].width === 8 && results[1].height === 4, "main got its own frame");
  eq(results[2], { fallback: 6 });
  eq(h.maxRunning, 1);
});

await test("C17 a throwing monitor lookup falls back (counted), and the primary never lists monitors", async () => {
  const h = makeHarness(writeOk);
  const broken = mon(5, 4, 2, { scale: 2 });
  const res = await h.mc.capture({ monitor: broken, monitors: () => { throw new Error("enumerate failed"); }, fallback: h.fallback });
  eq(res, { fallback: true });
  eq(h.calls.length, 0);
  eq(h.mc._state().consecutiveFailures, 1);
  const ok = await h.mc.capture({ monitor: TINY, monitors: () => { throw new Error("must not be called"); }, fallback: h.fallback });
  assert(ok.width === 8, "primary captured without listing monitors");
  const throwingGetter = { id: () => 9, isPrimary: () => { throw new Error("gone"); }, width: () => 1, height: () => 1, scaleFactor: () => 1 };
  eq(await h.mc.capture({ monitor: throwingGetter, monitors: () => [], fallback: h.fallback }), { fallback: true });
});

await test("C18 an image that is not 4 channels is rejected", async () => {
  const h = makeHarness(writeOk, { decode: async () => ({ buffer: Buffer.alloc(8 * 4 * 2), width: 8, height: 4, channels: 2 }) });
  eq(await h.capture(TINY, [TINY]), { fallback: true });
});

await test("C19 logs carry no temp or user path", async () => {
  const h = makeHarness(writeOk);
  const missingRoot = path.join(ROOT, "does-not-exist", "deeper");
  const mc = createMacCapture({ config: CONFIG, inputFormat: "rgba", execFile: () => ({ kill() {} }), tmpdir: missingRoot, log: { warn: (m) => h.warns.push(m) } });
  eq(await mc.capture({ monitor: TINY, monitors: () => [TINY], fallback: h.fallback }), { fallback: true });
  assert(h.warns.length >= 1, "failure logged");
  assert(h.warns.every((w) => !w.includes(ROOT) && !w.includes("vibe9-cap-") && !w.includes("does-not-exist")), `no path in: ${h.warns.join(" | ")}`);
});

await test("C20 production config: absolute binary, 5 s timeout, TIFF, failure limit, backend default", () => {
  const c = REMOTE_CONFIG.pipeline.macCapture;
  eq(c.binary, "/usr/sbin/screencapture");
  eq(c.timeoutMs, 5000);
  eq(c.imageFormat, "tiff");
  eq(c.failureLimit, 3);
  assert(process.env.VIBE9_MAC_CAPTURE ? true : REMOTE_CONFIG.pipeline.macCaptureBackend === "screencapture", "default backend");
});

await test("C21 colour: stored pixel values are kept, an embedded ICC profile is not applied", async () => {
  const w = 2, h = 2;
  const stored = Buffer.from([234, 51, 34, 255, 10, 200, 30, 255, 0, 0, 0, 255, 255, 255, 255, 255]);
  const tiff = await sharp(stored, { raw: { width: w, height: h, channels: 4 } }).withIccProfile("p3").tiff({ compression: "none" }).toBuffer();
  // The TIFF holds P3-encoded values (sharp converts when it attaches the profile); the stored ones are the truth.
  const asStored = await sharp(tiff, { ignoreIcc: true }).ensureAlpha().raw().toBuffer();
  const converted = await sharp(tiff).ensureAlpha().raw().toBuffer();
  assert(Buffer.compare(asStored, converted) !== 0, "precondition: default sharp decode would change the values");
  const tmp = newTmp();
  const mc = createMacCapture({
    config: CONFIG, inputFormat: "rgba", tmpdir: tmp,
    execFile: (b, args, o, cb) => { fs.writeFileSync(args[args.length - 1], tiff); setImmediate(() => cb(null)); return { kill() {} }; },
    log: { warn() {} }
  });
  const res = await mc.capture({ monitor: mon(1, w, h, { scale: 1, primary: true }), monitors: () => [], fallback: async () => ({ fallback: true }) });
  assert(!res.fallback, "decoded");
  assert(Buffer.compare(res.buffer, asStored) === 0, `values changed: ${[...res.buffer.subarray(0, 4)]}`);
});

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
