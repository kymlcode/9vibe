// Hardware video for a viewer: the program's output is split into messages, VideoStreamer steers a fake program, and the REAL
// remote handlers start it, fall back to tiles and clean up (stubs as in remoteSocketCleanup.test.mjs; the capture program is a
// small script, so nothing is captured).
// Run: node host/test/videoStream.test.mjs
import { register } from "node:module";
import { EventEmitter } from "node:events";
import { PassThrough } from "node:stream";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

globalThis.__robotLog = [];
globalThis.__robot = new Proxy({ getScreenSize: () => ({ width: 1000, height: 500 }) }, { get: (t, k) => t[k] ?? (() => {}) });
register(new URL("./remoteSocketStubs.mjs", import.meta.url));

const { HelperReader, parseVideoHeader } = await import("../features/remote/video/videoPacket.js");
const { VideoStreamer } = await import("../features/remote/video/VideoStreamer.js");
const { CaptureProgram, captureProgram } = await import("../features/remote/video/CaptureProgram.js");
const { readVideoOffer, readVideoRegion, findCaptureProgram } = await import("../features/remote/video/startVideo.js");
const { REMOTE_CONFIG } = await import("../features/remote/REMOTE_CONFIG.js");
const { WsProtocol } = await import("../transport/WsProtocol.js");

let pass = 0, fail = 0;
const test = async (name, fn) => {
  try { await fn(); pass++; console.log(`  ok  ${name}`); }
  catch (e) { fail++; console.error(`  FAIL  ${name}\n    ${e.message}`); }
};
const assert = (c, m) => { if (!c) throw new Error(m || "assert"); };
const eq = (a, b, m) => assert(JSON.stringify(a) === JSON.stringify(b), `${m || "not equal"}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (check, what, ms = 4000) => {
  const end = Date.now() + ms;
  while (!check()) { if (Date.now() > end) throw new Error(`timed out: ${what}`); await sleep(5); }
};

function picture({ key = false, seq = 1, bytes = 100, codec = 2 } = {}) {
  const b = Buffer.alloc(24 + bytes);
  b[0] = 1; b[1] = codec; b[2] = key ? 1 : 0;
  b.writeUInt32LE(seq, 4); b.writeDoubleLE(1234.5, 8); b.writeUInt16LE(2992, 16); b.writeUInt16LE(1934, 18); b.writeUInt16LE(151, 20);
  return b;
}
const message = (kind, body, viewer = 1) => { const h = Buffer.alloc(9); h.writeUInt32LE(body.length + 5, 0); h[4] = kind; h.writeUInt32LE(viewer, 5); return Buffer.concat([h, body]); };
const event = (o, viewer) => message(1, Buffer.from(JSON.stringify(o)), viewer);

await test("messages survive any cut, and a stream that is not ours is refused", () => {
  const all = Buffer.concat([event({ event: "started" }), message(2, picture({ key: true, bytes: 5000 })), message(2, picture({ seq: 2 }), 70000)]);
  for (const size of [1, 3, 7, 1000, all.length]) {
    const reader = new HelperReader();
    const got = [];
    for (let i = 0; i < all.length; i += size) got.push(...reader.push(all.subarray(i, i + size)));
    eq(got.map((m) => [m.kind, m.viewer, m.body.length]), [[1, 1, 19], [2, 1, 5024], [2, 70000, 124]], `cut ${size}`);
  }
  let threw = false;
  try { new HelperReader().push(Buffer.from("not a message at all")); } catch { threw = true; }
  assert(threw, "garbage is refused");
});

await test("the packet header", () => {
  eq(parseVideoHeader(picture({ key: true, seq: 7 })), { codec: "hevc", isKey: true, isRefinement: false, region: null, seq: 7, timestamp: 1234.5, width: 2992, height: 1934, hostDelayMs: 15.1 });
  assert(parseVideoHeader(Buffer.alloc(10)) === null && parseVideoHeader(picture({ codec: 9 })) === null && parseVideoHeader("x") === null);
});

await test("a viewer's offer is checked at the edge", () => {
  eq(readVideoOffer({ codecs: ["h264", "hevc"], maxFps: 60 }), { codec: "hevc", maxFps: 60 });
  eq(readVideoOffer({ codecs: ["h264"], maxFps: 500 }), { codec: "h264", maxFps: 60 });
  eq(readVideoOffer({ codecs: ["h264"], maxFps: "x" }), { codec: "h264", maxFps: 60 });
  for (const bad of [undefined, null, 1, "hevc", {}, { codecs: "hevc" }, { codecs: ["av1"] }]) assert(readVideoOffer(bad) === null, JSON.stringify(bad));
  assert(findCaptureProgram({ VIBE9_DESKTOP_STREAM: "off" }, "darwin") === null, "off");
  assert(findCaptureProgram({ VIBE9_DESKTOP_STREAM: process.execPath }, "linux") === null, "not a Mac");
  assert(findCaptureProgram({ VIBE9_DESKTOP_STREAM: "/nonexistent/program" }, "darwin") === null, "missing");
});

class FakeProgram extends EventEmitter {
  constructor() {
    super();
    this.pid = 1;
    this.stdin = new PassThrough(); this.stdout = new PassThrough(); this.stderr = new PassThrough();
    this.exitCode = null; this.signalCode = null; this.commands = [];
    this.stdin.on("data", (d) => {
      const commands = String(d).trim().split("\n").map((l) => JSON.parse(l));
      this.commands.push(...commands);
      if (!this.hangs) commands.filter((c) => c.op === "ping").forEach((c) => this.tell(c.viewer, { event: "pong" }));
    });
    this.stdin.on("end", () => this.exit(0));
  }
  exit(code) { if (this.exitCode !== null) return; this.exitCode = code; this.emit("exit", code); this.emit("close", code); }
  kill() { this.killed = true; this.exit(null); }
  ops(op, viewer) { return this.commands.filter((c) => c.op === op && (viewer === undefined || c.viewer === viewer)); }
  show(viewer, options) { this.stdout.write(message(2, picture(options), viewer)); }
  tell(viewer, o) { this.stdout.write(event(o, viewer)); }
}

const fast = { ...REMOTE_CONFIG.video, firstPictureMs: 300, resendMs: 20, keyEveryMs: 40, killAfterMs: 50, programIdleMs: 30, pingMs: 60, restartPausesMs: [10, 20], minStartIntervalMs: 0 };

/** A capture program that is no process; `programs` are the processes it started. */
function fakeProgram(overrides = {}, spawnProcess) {
  const programs = [];
  const program = new CaptureProgram({ binary: "/program", config: { ...fast, ...overrides }, spawnProcess: spawnProcess ?? (() => { const p = new FakeProgram(); programs.push(p); return p; }) });
  return { program, programs, opens: () => programs.flatMap((p) => p.ops("open")) };
}

function rig(overrides = {}, options = {}, shared = fakeProgram(overrides, options.spawnProcess)) {
  const sent = [], qualities = [], failures = [];
  const state = { accept: true, open: true, monitorChecks: 0, learned: undefined };
  const streamer = new VideoStreamer({
    program: shared.program, bounds: "0,0,1000,500", codec: "hevc", maxFps: 60, mode: "auto", config: { ...fast, ...overrides },
    send: (p) => { if (state.accept) sent.push(parseVideoHeader(p)); return state.accept; },
    isOpen: () => state.open, onMonitorCheck: () => state.monitorChecks++, onLearned: (l) => { state.learned = l; },
    onQuality: (q) => qualities.push(q), onFail: (r) => failures.push(r),
    ...options
  });
  streamer.start();
  return { streamer, sent, qualities, failures, state, programs: shared.programs, opens: shared.opens };
}

await test("pictures are numbered by the host and credits follow the acknowledgements", async () => {
  const { streamer, programs: [p], sent, qualities } = rig({}, { learned: { bitrate: 8_000_000 } });
  p.show(1, { key: true, seq: 91 });
  p.show(1, { seq: 92 });
  await until(() => sent.length === 2, "two pictures");
  eq(p.commands[0], { op: "open", viewer: 1, bounds: "0,0,1000,500", codec: "hevc", bitrate: 8000000, scale: 1, fps: 60, credits: 3 });
  eq(sent.map((s) => s.seq), [1, 2]);
  const credit = () => p.ops("credit").reduce((n, c) => n + c.n, 0);
  await until(() => credit() > 0, "credit");
  const before = credit();
  for (let i = 0; i < 4; i++) p.show(1);
  await until(() => sent.length === 6, "six pictures");
  streamer.ack(6);
  await until(() => credit() > before, "credit after the ack");
  for (const bad of [undefined, null, "2", 2.5, -1, 0, 99, NaN]) streamer.ack(bad);
  eq(qualities[0], { mode: "auto", tier: "ultra", outputScale: 1, jpegQuality: 0, rttMs: null, codec: "hevc", bitrate: 8000000, fps: 60 });
  streamer.setMode("smooth");
  await until(() => p.ops("tune").length === 1, "tune");
  eq(p.ops("tune")[0], { op: "tune", bitrate: 2000000, scale: 0.42, fps: 60, viewer: 1 });
  eq(qualities.at(-1).tier, "smooth");
  streamer.stop();
  p.show(1);
  await until(() => p.ops("close", 1).length === 1, "closed");
  await until(() => p.exitCode !== null, "a program without viewers ends after a while");
  eq([sent.length, p.killed], [6, undefined]);
});

await test("after a picture the connection did not take, nothing goes out until a key frame", async () => {
  const { streamer, programs: [p], sent, state } = rig();
  p.show(1, { key: true });
  await until(() => sent.length === 1, "first");
  state.accept = false;
  p.show(1);
  await until(() => p.ops("key").length === 1, "a key frame is asked for");
  state.accept = true;
  p.show(1);
  p.show(1, { key: true });
  p.show(1);
  await until(() => sent.length === 3, "key and the next");
  eq(sent.map((s) => [s.seq, s.isKey]), [[1, true], [2, true], [3, false]], "no gap, and no picture before the key");
  streamer.stop();
});

await test("a viewer that asks for key frames all the time gets few", async () => {
  const { streamer, programs } = rig();
  for (let i = 0; i < 50; i++) { streamer.requestKey(); await sleep(2); }
  const n = programs[0].ops("key").length;
  assert(n >= 2 && n <= 6, `${n} key requests in about 100 ms with one per 40 ms`);
  streamer.stop();
});

await test("all viewers share one process, and each gets only its own", async () => {
  const shared = fakeProgram();
  const a = rig({}, {}, shared), b = rig({}, { bounds: "1000,0,500,500" }, shared);
  const p = shared.programs[0];
  await until(() => shared.opens().length === 2, "two viewers");
  eq([shared.programs.length, shared.opens().map((o) => [o.viewer, o.bounds])], [1, [[1, "0,0,1000,500"], [2, "1000,0,500,500"]]]);
  p.show(1, { key: true });
  p.show(2, { key: true }); p.show(2);
  await until(() => b.sent.length === 2, "pictures");
  eq(a.sent.length, 1);
  p.tell(2, { event: "error", code: "permission", message: "no" });
  await until(() => b.failures.length === 1, "told");
  p.show(2);
  p.show(1);
  await until(() => a.sent.length === 2, "the other one goes on");
  eq([a.failures, b.sent.length], [[], 2]);
  a.streamer.stop();
  const c = rig({}, {}, shared);
  await sleep(60);
  eq([shared.programs.length, p.exitCode], [1, null], "somebody new within the pause: the process stays");
  c.streamer.stop();
  await until(() => p.exitCode !== null, "nobody left");
  const d = rig({}, {}, shared);
  eq(shared.programs.length, 2, "then a new one");
  d.streamer.stop();
});

await test("a capture that falls silent again and again, but worked in between, is never given up", async () => {
  // [ms between two pictures of one start, whether the pictures count as a run that worked]
  for (const [pause, isKept] of [[60, true], [0, false], [null, false]]) {
    const { streamer, programs: [p], sent, failures, opens } = rig({ goodRunMs: 40 });
    for (let i = 1; i <= 5 && failures.length === 0; i++) {
      await until(() => opens().length === i, `start ${i}`);
      const before = sent.length;
      if (pause !== null) { p.show(i, { key: true }); await until(() => sent.length === before + 1, `picture ${i}`); }
      if (pause) { await sleep(pause); p.show(i); await until(() => sent.length === before + 2, `second picture ${i}`); }
      // One picture and then silence is not a run, however long the silence took to notice.
      else await sleep(60);
      p.tell(i, { event: "error", code: "capture", message: "no call from the capture service for 5 s" });
      await until(() => opens().length === i + 1 || failures.length === 1, `after ending ${i}`);
    }
    eq([failures.length, opens().length], isKept ? [0, 6] : [1, 3], `pause ${pause}`);
    streamer.stop();
  }
});

await test("a process that ends is started again for everybody; after that the caller is told once", async () => {
  const shared = fakeProgram();
  const a = rig({}, {}, shared), b = rig({}, {}, shared);
  const { programs } = shared;
  programs[0].show(1, { key: true }); programs[0].show(2, { key: true });
  await until(() => a.sent.length + b.sent.length === 2, "first");
  programs[0].exit(4);
  eq([programs.length, a.state.monitorChecks], [1, 1], "first it is looked whether the display changed");
  await until(() => programs.length === 2 && programs[1].ops("open").length === 2, "one second process for both");
  programs[1].show(3);
  programs[1].show(3, { key: true });
  await until(() => a.sent.length === 2, "goes on");
  eq(a.sent.map((s) => [s.seq, s.isKey]), [[1, true], [2, true]], "the numbering goes on, from a key frame");
  b.streamer.stop();
  programs[1].exit(4);
  await until(() => programs.length === 3, "third process");
  programs[2].exit(4);
  eq([a.failures, b.failures], [["exit 4"], []]);
  await sleep(60);
  eq(programs.length, 3);
});

await test("the display that was lost is replaced by the one that is current when the stream starts again", async () => {
  const { programs: [p], opens, sent, streamer, failures } = rig({}, { onMonitorCheck: () => streamer.setBounds("0,0,1728,1117") });
  p.show(1, { key: true });
  await until(() => sent.length === 1, "first");
  p.tell(1, { event: "error", code: "display", message: "gone" });
  await until(() => opens().length === 2, "again");
  eq(opens()[1].bounds, "0,0,1728,1117");
  await sleep(40);
  eq([opens().length, failures, p.exitCode], [2, [], null], "one start for both reasons");
  streamer.stop();
});

await test("a stream that never showed anything gets one more try, a refused capture all of them; one the person stopped gets none", async () => {
  for (const [code, opens] of [["encoder", 2], ["capture", 3]]) {
    const a = rig();
    for (let viewer = 1; viewer <= opens; viewer++) {
      await until(() => a.opens().length === viewer, "opened");
      eq(a.failures, []);
      a.programs[0].tell(viewer, { event: "error", code, message: "x" });
    }
    await until(() => a.failures.length === 1, "told");
    eq([a.failures, a.opens().length, a.programs.length, a.programs[0].killed], [[`${code}: x`], opens, 1, undefined], "always the same process");
  }
  const b = rig();
  b.programs[0].show(1, { key: true });
  b.programs[0].tell(1, { event: "error", code: "user-stopped", message: "The user stopped the stream" });
  await sleep(50);
  eq([b.failures, b.opens().length], [["user-stopped: The user stopped the stream"], 1]);
});

await test("a process that does not answer a request for a key frame is replaced, unless it waits for the viewer", async () => {
  const { programs, sent, streamer } = rig({ firstPictureMs: 60, firstCredits: 2 });
  programs[0].show(1, { key: true });
  await until(() => sent.length === 1, "first");
  await sleep(100);
  eq(programs.length, 1, "a still screen is no reason");
  streamer.requestKey();
  await until(() => programs.length === 2, "second process");
  assert(programs[0].exitCode === null || programs[0].exitCode === 0 || programs[0].killed, "the first one ends");
  programs[1].show(2, { key: true, bytes: 5_000_000 });
  await until(() => sent.length === 2, "a huge one");
  streamer.rate.unused = 0;                                    // the byte window is full, so nothing more was granted
  streamer.requestKey();
  await sleep(150);
  eq(programs.length, 2);
  streamer.stop();
});

await test("a viewer that gets nothing while others do does not cost them the process", async () => {
  const shared = fakeProgram({ firstPictureMs: 60 });
  const a = rig({ firstPictureMs: 60 }, {}, shared), b = rig({ firstPictureMs: 60 }, {}, shared);
  const timer = setInterval(() => { shared.programs[0].show(1, { key: true }); a.streamer.ack(a.streamer.seq); }, 10);
  await until(() => b.failures.length === 1, "told");
  clearInterval(timer);
  eq([b.failures, a.failures, shared.programs.length, shared.programs[0].exitCode], [["no picture"], [], 1, null]);
  a.streamer.stop();
});

await test("nobody loses a still screen because another viewer waits in vain, unless the process hangs", async () => {
  for (const hangs of [false, true]) {
    const shared = fakeProgram({ firstPictureMs: 60 });
    const a = rig({ firstPictureMs: 60 }, {}, shared);
    const p = shared.programs[0];
    p.hangs = hangs;
    p.show(1, { key: true });
    await until(() => a.sent.length === 1, "first");
    const b = rig({ firstPictureMs: 60 }, {}, shared);
    await until(() => b.failures.length === 1, "told");
    if (hangs) {
      await until(() => shared.programs[1]?.ops("open").length === 1, "the next process");
      shared.programs[1].show(shared.programs[1].ops("open")[0].viewer, { key: true });
    }
    await sleep(150);
    eq([p.ops("ping").length, shared.programs.length, p.exitCode], hangs ? [1, 2, 0] : [1, 1, null], hangs ? "hangs" : "answers");
    eq(a.failures, []);
    a.streamer.stop();
  }
});

await test("a process that was not allowed to capture is not asked again", async () => {
  const shared = fakeProgram({ programIdleMs: 60000 });
  const a = rig({}, {}, shared);
  shared.programs[0].tell(1, { event: "error", code: "permission", message: "no" });
  await until(() => a.failures.length === 1, "told");
  const b = rig({}, {}, shared);
  eq(shared.programs.length, 2, "the next viewer gets a new one");
  b.streamer.stop();
  shared.programs[1].exit(0);
});

await test("a process that cannot be started at all: told, no timers left", async () => {
  const thrown = rig({}, { spawnProcess: () => { throw Object.assign(new Error("x"), { code: "EBADARCH" }); } });
  eq(thrown.failures, [], "not during the start");
  await until(() => thrown.failures.length === 1, "told");
  const noPipes = rig({}, { spawnProcess: () => { const c = new EventEmitter(); setTimeout(() => c.emit("error", Object.assign(new Error("x"), { code: "EMFILE" })), 5); return c; } });
  await until(() => noPipes.failures.length === 1, "told");
  eq([thrown.failures, noPipes.failures], [["spawn: EBADARCH"], ["spawn: EMFILE"]]);
  for (const r of [thrown, noPipes]) {
    eq([r.streamer.ended, r.streamer.timers.size, r.failures.length], [true, 0, 1]);
    r.streamer.requestKey(); r.streamer.ack(1); r.streamer.setMode("smooth"); r.streamer.setBounds("1,1,1,1"); r.streamer.stop();
  }
});

await test("the carrier is gone, not just busy: the caller is told instead of trying forever", async () => {
  const { programs: [p], failures, sent, state } = rig();
  p.show(1, { key: true });
  await until(() => sent.length === 1, "first");
  state.accept = state.open = false;
  p.show(1);
  await until(() => failures.length === 1, "told");
  eq(failures, ["connection"]);
});

await test("the first picture is small; what its ack teaches is used at once and by the next stream", async () => {
  let t = 0;
  const asked = async (r) => { await until(() => r.opens().length === 1, "open"); const { bitrate, scale, fps } = r.opens()[0]; return [bitrate, scale, fps]; };
  const firstAck = async (r, ms) => {
    r.programs[0].show(1, { key: true, bytes: 60_000 });
    await until(() => r.sent.length === 1, "first");
    t += ms;
    r.streamer.ack(1);
    await until(() => r.programs[0].ops("tune").length === 1, "tune");
    const { bitrate, scale, fps } = r.programs[0].ops("tune")[0];
    r.streamer.stop();
    return [bitrate, scale, fps];
  };
  const a = rig({}, { now: () => t });
  eq(await asked(a), [2_000_000, 0.5, 60]);
  eq(await firstAck(a, 1600), [400_000, 0.4, 30], "60 KB in 1.6 s: 300 kbit/s");
  eq(a.state.learned, { bitrate: 400_000 });
  const b = rig({}, { learned: a.state.learned });
  eq(await asked(b), [400_000, 0.4, 30]);
  b.streamer.stop();
  eq(await firstAck(rig({}, { now: () => t }), 40), [8_000_000, 1, 60]);
  const d = rig({}, { mode: "high", now: () => t });
  eq(await asked(d), [2_000_000, 0.8, 60]);
  eq(await firstAck(d, 40), [8_000_000, 0.8, 60], "a fixed size still gets its bitrate");
});

await test("no permission, no picture, no program: the caller is told, with the reason", async () => {
  const a = rig();
  a.programs[0].tell(1, { event: "error", code: "permission", message: "Screen Recording is not allowed" });
  await sleep(30);
  eq([a.failures, a.opens().length], [["permission: Screen Recording is not allowed"], 1], "not tried again");
  const b = rig({ firstPictureMs: 40 });
  await until(() => b.failures.length === 1, "timeout");
  eq(b.failures, ["no picture"]);
  await until(() => b.programs[0].exitCode !== null || b.programs[0].killed, "and the process ends");
  const c = rig();
  c.programs[0].emit("error", Object.assign(new Error("x"), { code: "ENOENT" }));
  c.programs[0].exit(-2);
  eq(c.failures, ["spawn: ENOENT"]);
  const d = rig();
  d.programs[0].stdout.write("this is not our program, it just prints text");
  await until(() => d.failures.length === 1, "garbage");
  assert(d.failures[0].startsWith("protocol"), d.failures[0]);
  const e = rig();
  e.programs[0].exit(2);
  eq(e.failures, ["exit 2"], "a program that does not know what it is asked");
});

await test("another display is another stream of the same process; the same display is not", async () => {
  const { streamer, programs, opens, failures, sent } = rig();
  eq(streamer.setBounds("0,0,1000,500"), false);
  eq(streamer.setBounds("-1920,0,1920,1080"), true);
  await until(() => opens().length === 2, "second stream");
  eq([opens()[1].bounds, programs.length, programs[0].ops("close", 1).length], ["-1920,0,1920,1080", 1, 1]);
  programs[0].show(1, { key: true });
  programs[0].show(2, { key: true });
  await until(() => sent.length === 1, "a picture");
  await sleep(10);
  eq([failures, sent.length], [[], 1], "nothing of the old one goes out");
  streamer.stop();
});

await test("choosing displays quickly starts one stream for the last choice", async () => {
  const { streamer, programs: [p], opens, sent } = rig({ minStartIntervalMs: 60 });
  p.show(1, { key: true });
  await until(() => sent.length === 1, "first");
  for (let i = 1; i <= 8; i++) streamer.setBounds(`${i},0,1000,500`);
  p.show(1);
  await until(() => opens().length === 2, "second stream");
  await sleep(90);
  eq([opens().length, opens()[1].bounds, sent.length], [2, "8,0,1000,500", 1]);
  streamer.stop();
});

await test("asking again goes on with what runs, with a key frame and fresh credit", async () => {
  const { streamer, programs: [p], opens, sent, qualities, failures } = rig({}, { learned: { bitrate: 8_000_000 } });
  const request = { codec: "hevc", maxFps: 60, bounds: "0,0,1000,500", mode: "auto" };
  eq(streamer.resume({ ...request }), true, "while it is still starting");
  for (let i = 0; i < 3; i++) p.show(1, { key: i === 0 });
  await until(() => sent.length === 3, "three pictures, none confirmed");
  const credit = () => p.ops("credit").reduce((n, c) => n + c.n, 0);
  const before = [credit(), p.ops("key").length, qualities.length];
  const told = [];
  await sleep(50);
  eq(streamer.resume({ ...request, onFail: (r) => told.push(r) }), true);
  await until(() => p.ops("key").length > before[1], "a key frame is asked for");
  eq([credit() > before[0], qualities.length > before[2], opens().length], [true, true, 1]);
  p.show(1);
  p.show(1, { key: true });
  await until(() => sent.length === 4, "the key frame");
  eq([sent[3].isKey, sent[3].seq], [true, 4], "the numbers go on, and what builds on lost pictures is left out");
  eq(streamer.resume({ ...request, codec: "h264" }), false, "another codec is another stream");
  eq(streamer.resume({ ...request, bounds: "9,0,1000,500", onFail: (r) => told.push(r) }), true);
  await until(() => opens().length === 2, "another display is another stream");
  p.tell(2, { event: "error", code: "permission", message: "no" });
  await until(() => told.length === 1, "told");
  eq([told, failures], [["permission: no"], []], "the newest request is told");
  eq(streamer.resume({ ...request }), false, "one that gave up is not taken again");
});

await test("questions to the program: answered, in time or not at all, and the typing place is watched over a new process", async () => {
  const { program, programs } = fakeProgram({ programIdleMs: 0 });
  eq(await program.ask({ op: "windows" }, 1000), null, "no program runs, and none is started for it");
  const places = [];
  const unwatch = program.watchTyping((e) => places.push(e.field));
  const request = { bounds: "0,0,1000,500", codec: "hevc", bitrate: 1, scale: 1, fps: 60, credits: 3 };
  const ended = [];
  const viewer = program.open(request, { onPicture() {}, onEnd: (r) => ended.push(r) });
  const [p] = programs;
  await until(() => p.ops("typing").length === 1, "the watch reaches the program");
  p.tell(p.ops("typing")[0].viewer, { event: "typing", field: 1 });
  const first = program.ask({ op: "hit", x: 1, y: 2 }, 1000), second = program.ask({ op: "windows" }, 1000);
  await until(() => p.ops("windows").length === 1, "asked");
  p.tell(p.ops("windows")[0].viewer, { event: "windows", windows: [] });
  p.tell(p.ops("hit")[0].viewer, { event: "hit", kind: "unknown" });
  eq([(await first).kind, (await second).windows], ["unknown", []], "each gets its own answer");
  eq(await program.ask({ op: "hit", x: 1, y: 2 }, 20), null, "too late");
  p.tell(p.ops("hit")[1].viewer, { event: "hit", kind: "unknown" });
  const open = program.ask({ op: "hit", x: 1, y: 2 }, 1000);
  p.exit(2);
  eq([await open, ended, program.questions.size], [null, ["exit 2"], 0], "nobody waits for a program that is gone");
  viewer.close();
  program.open(request, { onPicture() {}, onEnd() {} });
  await until(() => programs[1]?.ops("typing").length === 1, "the new process is asked again");
  programs[1].tell(programs[1].ops("typing")[0].viewer, { event: "typing", field: 2 });
  await until(() => places.length === 2, "both places");
  eq(places, [1, 2]);
  unwatch(); unwatch();
  await until(() => programs[1].ops("typing").length === 2, "and told when it is over");
  eq(programs[1].ops("typing")[1].on, false);
});

await test("a region (roadmap 1.7): checked at the edge, told to the program, and again when it starts over", async () => {
  eq(readVideoRegion({ x: 0.25, y: 0.1, w: 0.5, h: 0.333333 }), { x: 0.25, y: 0.1, w: 0.5, h: 0.3333 });
  for (const whole of [null, undefined, 1, "x", [], {}, { x: 0, y: 0, w: 1, h: 1 }, { x: 0, y: 0, w: 0, h: 0.5 }, { x: NaN, y: 0, w: 0.5, h: 0.5 },
    { x: 0, y: 0, w: 0.5, h: "0.5" }, { x: 9, y: 0, w: 0.5, h: 0.5 }]) {
    eq(readVideoRegion(whole), null, JSON.stringify(whole));
  }
  const region = { x: 0.25, y: 0.25, w: 0.5, h: 0.5 };
  const r = rig({}, { region });
  const program = () => r.programs.at(-1);
  eq(program().ops("region").map((c) => c.rect), ["0.25,0.25,0.5,0.5"], "right after the open");
  eq(program().commands.findIndex((c) => c.op === "region") > program().commands.findIndex((c) => c.op === "open"), true);
  r.streamer.setRegion({ ...region });
  eq(program().ops("region").length, 1, "the same again is nothing new");
  r.streamer.setRegion(null);
  eq(program().ops("region").at(-1).rect, undefined, "all of it");
  r.streamer.setRegion(region);
  program().exit(1);                                               // the program ended: the next one is told too
  await until(() => r.programs.length === 2 && program().ops("region").length === 1, "told again");
  eq(program().ops("region")[0].rect, "0.25,0.25,0.5,0.5");
  eq(parseVideoHeader(Buffer.concat([picture({ key: true }).subarray(0, 24), Buffer.from([0, 64, 0, 128, 255, 127, 255, 127]), Buffer.alloc(4)])).region, null,
    "no flag, no region");
  const flagged = Buffer.concat([picture({ key: true }).subarray(0, 24), Buffer.from([0, 64, 0, 128, 255, 127, 255, 127]), Buffer.alloc(4)]);
  flagged[2] |= 4;
  eq(parseVideoHeader(flagged).region.map((v) => Math.round(v * 1000) / 1000), [0.25, 0.5, 0.5, 0.5]);
  r.streamer.stop();
});

await test("the WebSocket carrier: uncompressed, refused when the link stands still", () => {
  const calls = [];
  let buffered = 0;
  const ws = new WsProtocol();
  ws._socket = {
    connected: true, conn: { transport: { name: "websocket", socket: { get bufferedAmount() { return buffered; } } } },
    compress(v) { calls.push(["compress", v]); return this; }, emit(...a) { calls.push([a[0], a[1].length]); }
  };
  assert(ws.sendVideo(picture()) === true);
  eq(calls, [["compress", false], ["video-bin-v1", 124]]);
  buffered = 3 * 1024 * 1024;
  assert(ws.sendVideo(picture()) === false);
});

// ─── the real handlers with a script as the capture program ───────────────────
if (process.platform === "darwin") {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "video-test-"));
  const script = (name, body) => {
    const file = path.join(dir, name);
    fs.writeFileSync(file, `#!${process.execPath}\n${body}`, { mode: 0o755 });
    return file;
  };
  const common = `
    const write = (kind, viewer, body) => { const h = Buffer.alloc(9); h.writeUInt32LE(body.length + 5, 0); h[4] = kind; h.writeUInt32LE(viewer, 5); process.stdout.write(Buffer.concat([h, body])); };
    const tell = (viewer, o) => write(1, viewer, Buffer.from(JSON.stringify(o)));
    let rest = "";
    process.stdin.on("data", (d) => { const lines = (rest + d).split("\\n"); rest = lines.pop(); for (const l of lines) command(JSON.parse(l)); }).on("end", () => process.exit(0));`;
  const pictures = script("pictures.cjs", `${common}
    const pic = (viewer, key) => { const b = Buffer.alloc(24 + 50); b[0] = 1; b[1] = 2; b[2] = key ? 1 : 0; write(2, viewer, b); };
    const timers = {};
    const command = ({ op, viewer }) => {
      if (op === "open") { tell(viewer, { event: "started" }); pic(viewer, true); timers[viewer] = setInterval(() => pic(viewer, false), 10); }
      if (op === "key") pic(viewer, true);
      if (op === "close") clearInterval(timers[viewer]);
      if (op === "hit") tell(viewer, { event: "hit", kind: "control", rect: [495, 245, 10, 10] });
      if (op === "windows") tell(viewer, { event: "windows", windows: [{ id: 5, app: "Xcode", bundle: "b", title: "9vibe", minimized: false, rect: [0, 0, 500, 250] }] });
      if (op === "show") tell(viewer, { event: "shown", rect: [0, 0, 500, 250] });
      if (op === "typing") tell(viewer, { event: "typing", field: 1, rect: [100, 100, 0, 20], caret: true });
    };`);
  const refused = (code) => script(`${code}.cjs`, `${common}
    const command = ({ op, viewer }) => { if (op === "open") tell(viewer, { event: "error", code: "${code}", message: "no" }); };`);

  const denied = refused("permission"), stoppedByUser = refused("user-stopped");
  // Refuses to capture as often as the file `fails` says, counting every open in `opens`, then shows pictures.
  const flaky = script("flaky.cjs", `${common}
    const fs = require("node:fs"), path = require("node:path");
    const file = (name) => path.join(${JSON.stringify(dir)}, name);
    const pic = (viewer, key) => { const b = Buffer.alloc(24 + 50); b[0] = 1; b[1] = 2; b[2] = key ? 1 : 0; write(2, viewer, b); };
    const timers = {};
    const command = ({ op, viewer }) => {
      if (op === "close") clearInterval(timers[viewer]);
      if (op === "key") pic(viewer, true);
      if (op !== "open") return;
      const opens = Number(fs.readFileSync(file("opens"), "utf8")) + 1;
      fs.writeFileSync(file("opens"), String(opens));
      if (opens <= Number(fs.readFileSync(file("fails"), "utf8"))) return tell(viewer, { event: "error", code: "capture", message: "silent" });
      tell(viewer, { event: "started" }); pic(viewer, true); timers[viewer] = setInterval(() => pic(viewer, false), 10);
    };`);
  const flakyRun = (fails) => {
    fs.writeFileSync(path.join(dir, "fails"), String(fails));
    fs.writeFileSync(path.join(dir, "opens"), "0");
  };
  const opensSoFar = () => Number(fs.readFileSync(path.join(dir, "opens"), "utf8"));

  REMOTE_CONFIG.video.programIdleMs = 50;
  const shared = captureProgram(pictures);
  const { checkRemoteAvailable, setupRemoteHandlers, getResourceManager } = await import("../features/remote/remoteSocket.js");
  assert(await checkRemoteAvailable() === true);

  const connect = async (id) => {
    const handlers = new Map(), out = [], video = [];
    const protocol = {
      emit: (name, payload) => out.push([name, payload]), sendTiles: ({ tiles }) => tiles, close() {}, _adapters: new Map(), _host: { peerId: id },
      canSendVideo: () => true, sendVideo: (p) => { video.push(parseVideoHeader(p)); return true; }
    };
    const s = {
      id, connected: true, data: { auth: { deviceId: "phone", apiKey: "k" }, protocol }, handshake: { auth: {}, headers: {} },
      on(ev, fn) { handlers.set(ev, fn); return this; }, emit() { return true; }, fire: (ev, ...a) => handlers.get(ev)?.(...a)
    };
    await setupRemoteHandlers(s, "k");
    const client = getResourceManager().getClient(id);
    client.tileFrames = 0;
    client.tileManager.detectChangedTilesWithHashes = async () => { client.tileFrames++; return { tiles: [], currentHashes: [] }; };
    return { s, out, video, client, names: () => out.map((e) => e[0]) };
  };
  const alive = (p) => { try { process.kill(p, 0); return true; } catch { return false; } };

  await test("start-streaming with an offer: video and no tiles; stop and disconnect end the program", async () => {
    process.env.VIBE9_DESKTOP_STREAM = pictures;
    const { s, out, video, client, names } = await connect("v1");
    s.fire("set-focus", { rect: null, zoom: 1, viewerWidth: 400, dpr: 3, quality: "auto" });
    await s.fire("start-streaming", { video: { codecs: ["hevc"], maxFps: 60 } });
    await until(() => video.length >= 3, "pictures");
    eq(video[0].isKey, true);
    eq(client.tileFrames, 0, "no tile capture");
    eq(client.video.bounds, "0,0,1000,500");
    assert(names().includes("screen-dimensions"), "dimensions as always");
    eq(out.filter((e) => e[0] === "stream-quality").at(-1)[1].codec, "hevc");
    s.fire("video-ack", { seq: video.at(-1).seq });
    s.fire("video-ack"); s.fire("video-key"); s.fire("video-ack", { seq: "x" });
    const source = client.video.source;
    const { pid } = shared.child;
    const shown = video.length;
    await s.fire("start-streaming", { video: { codecs: ["hevc"], maxFps: 60 } });
    eq([client.video.source === source, shared.viewers.size], [true, 1], "asking again goes on with the stream");
    await until(() => video.length > shown, "and with the pictures");
    await s.fire("start-streaming", { video: { codecs: ["h264"], maxFps: 60 } });
    eq([client.video.source === source, shared.viewers.size, shared.child.pid === pid], [false, 1, true], "another codec is another stream of the same process");
    s.fire("stop-streaming");
    eq([client.video, shared.viewers.size], [null, 0], "stop-streaming ends it");
    await s.fire("start-streaming", { video: { codecs: ["hevc"], maxFps: 60 } });
    eq(shared.viewers.size, 1);
    client.tileFrames = 0;
    await s.fire("start-streaming");
    eq([client.video, shared.viewers.size], [null, 0], "asking without video ends it");
    await until(() => client.tileFrames > 0, "and brings tiles");
    await s.fire("start-streaming", { video: { codecs: ["hevc"], maxFps: 60 } });
    eq([shared.viewers.size, shared.child.pid === pid], [1, true]);
    s.fire("disconnect", "x");
    eq(shared.viewers.size, 0, "disconnect ends it");
    await until(() => !alive(pid), "and the process, when nobody watches");
  });

  await test("no offer, or no carrier for it: tiles as before", async () => {
    process.env.VIBE9_DESKTOP_STREAM = pictures;
    const { s, client, video } = await connect("v2");
    await s.fire("start-streaming");
    await until(() => client.tileFrames > 0, "tiles");
    eq([video.length, client.video], [0, null]);
    s.fire("stop-streaming");
    client.protocol.canSendVideo = () => false;
    client.tileFrames = 0;
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => client.tileFrames > 0, "tiles without a WebSocket");
    s.fire("disconnect", "x");
  });

  await test("a program that cannot capture: the viewer is told and gets tiles, once", async () => {
    process.env.VIBE9_DESKTOP_STREAM = denied;
    const { s, out, client } = await connect("v3");
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => client.tileFrames > 1, "tiles");
    eq(out.filter((e) => e[0] === "video-stopped"), [["video-stopped", { reason: "permission" }]]);
    eq(client.video, null);
    s.fire("disconnect", "x");
  });

  await test("a program that cannot be started: the host goes on, with dimensions first and then tiles", async () => {
    const notAProgram = script("bad.cjs", "");
    fs.writeFileSync(notAProgram, "#!/nonexistent/interpreter\n", { mode: 0o755 });
    for (const program of [dir, notAProgram]) {                  // a directory passes the "may run" check and then does not start
      process.env.VIBE9_DESKTOP_STREAM = program;
      const { s, out, client, names } = await connect(`spawn-${path.basename(program)}`);
      await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
      await until(() => client.tileFrames > 1, "tiles");
      eq(out.filter((e) => e[0] === "video-stopped"), [["video-stopped", { reason: "spawn" }]]);
      assert(names().includes("screen-dimensions"), "dimensions");
      eq(client.video, null);
      s.fire("disconnect", "x");
    }
  });

  await test("sharing stopped by the person at the computer: no other way around it", async () => {
    process.env.VIBE9_DESKTOP_STREAM = stoppedByUser;
    const { s, out, client } = await connect("user");
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => out.some((e) => e[0] === "video-stopped"), "told");
    await sleep(200);
    eq(out.filter((e) => e[0] === "video-stopped"), [["video-stopped", { reason: "user-stopped" }]]);
    eq([client.tileFrames, client.isStreaming], [0, false]);
    s.fire("disconnect", "x");
  });

  await test("while video runs: the same display again, or a whole frame, is a key frame; the pointer is never in the picture", async () => {
    process.env.VIBE9_DESKTOP_STREAM = pictures;
    const { s, out, video, client } = await connect("v5");
    client.tileManager.cursorCaptured = true;
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => video.length >= 1, "pictures");
    eq(out.filter((e) => e[0] === "screen-dimensions").map((e) => e[1].cursorCaptured).includes(true), false);
    let keys = 0;
    client.video.requestKey = () => keys++;
    const { source } = client.video;
    await s.fire("select_monitor", { index: 0 });
    await s.fire("request-screen-with-hashes", { tileHashes: [] });
    await s.fire("request-screen");
    eq([keys, client.video.source === source], [3, true]);
    s.fire("disconnect", "x");
  });

  await test("what is on the desktop: only with video, and only with the permission to control it", async () => {
    process.env.VIBE9_DESKTOP_STREAM = pictures;
    const { refreshPermissionsAsync, getPermissions } = await import("../api/ui.js");
    assert(typeof refreshPermissionsAsync === "function");
    const { s, out, client } = await connect("v6");
    const ask = (name, data) => new Promise((resolve) => s.fire(name, data, resolve));
    eq(await ask("desktop-windows"), { windows: null }, "nothing streams");
    s.fire("typing-watch", { on: true });
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    const dimensions = () => out.filter((e) => e[0] === "screen-dimensions").at(-1)[1];
    eq([dimensions().clickAtOnce, dimensions().assist], [true, getPermissions().accessibility ? { width: 1000, height: 500 } : undefined]);
    eq(await ask("desktop-windows", {}), { windows: [{ id: 5, app: "Xcode", bundle: "b", title: "9vibe", minimized: false }] });
    eq(await ask("desktop-show", { id: 5 }), { shown: { monitorIndex: 0, rect: { x: 0, y: 0, w: 50, h: 50 } } });
    eq(await ask("desktop-show", { id: "5" }), { shown: null });
    s.fire("desktop-windows"); s.fire("desktop-show", null); s.fire("typing-watch");
    s.fire("typing-watch", { on: true });
    await until(() => out.some((e) => e[0] === "typing-place"), "where the person types");
    eq(out.find((e) => e[0] === "typing-place")[1], { field: 1, rect: { x: 10, y: 20, w: 0, h: 4 }, caret: true });
    s.fire("mouse-click", { x: 50, y: 50, smallest: { w: 2, h: 4 } });
    await until(() => out.some((e) => e[0] === "click-withheld"), "too small");
    eq(out.find((e) => e[0] === "click-withheld")[1], { x: 50, y: 50, rect: { x: 49.5, y: 49, w: 1, h: 2 } });
    eq(shared.typingWatchers.size, 1);
    s.fire("stop-streaming");
    eq([client.assist, shared.typingWatchers.size], [null, 0], "over with the stream");
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    s.fire("typing-watch", { on: true });
    s.fire("disconnect", "x");
    eq(shared.typingWatchers.size, 0, "and with the connection");
  });

  await test("video-region: kept for the connection, passed to the stream, forgotten by a new start", async () => {
    process.env.VIBE9_DESKTOP_STREAM = pictures;
    const { s, video, client } = await connect("region");
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => video.length >= 1, "pictures");
    s.fire("video-region", { x: 0.1, y: 0.2, w: 0.3, h: 0.3 });
    eq([client.videoRegion, client.video.region], [{ x: 0.1, y: 0.2, w: 0.3, h: 0.3 }, { x: 0.1, y: 0.2, w: 0.3, h: 0.3 }]);
    s.fire("video-region", { x: "a" });
    eq([client.videoRegion, client.video.region], [null, null], "anything else is all of the display");
    s.fire("video-region", { x: 0.1, y: 0.2, w: 0.3, h: 0.3 });
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    eq([client.videoRegion, client.video.region], [null, null], "the client says it again after a start");
    s.fire("stop-streaming");
    s.fire("video-region", { x: 0.1, y: 0.2, w: 0.3, h: 0.3 });
    eq(client.video, null, "no stream, nothing to tell");
    s.fire("disconnect", "x");
  });

  await test("a stopped stream does not turn into tiles", async () => {
    process.env.VIBE9_DESKTOP_STREAM = denied;
    const { s, out, client } = await connect("v4");
    const starting = s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    s.fire("stop-streaming");
    await starting;
    await sleep(300);
    eq([client.tileFrames, out.filter((e) => e[0] === "video-stopped").length], [0, 0]);
    s.fire("disconnect", "x");
  });
  // Video that fell back to tiles is tried again; tiles go on until it shows, and two tile loops never run at once.
  const withRetries = async (name, fn, retryAfterTilesMs = [100, 200]) => {
    const saved = { ...REMOTE_CONFIG.video };
    Object.assign(REMOTE_CONFIG.video, { restartPausesMs: [10, 20], retryAfterTilesMs });
    process.env.VIBE9_DESKTOP_STREAM = flaky;
    try { await test(name, fn); } finally { Object.assign(REMOTE_CONFIG.video, saved); }
  };
  const countTiles = (client) => {
    const loops = { inside: 0, most: 0 };
    client.tileManager.detectChangedTilesWithHashes = async () => {
      loops.inside++; loops.most = Math.max(loops.most, loops.inside);
      await sleep(5);
      loops.inside--; client.tileFrames++;
      return { tiles: [], currentHashes: [] };
    };
    return loops;
  };
  const stops = (out) => out.filter((e) => e[0] === "video-stopped").map((e) => e[1]);

  await withRetries("video that fell back to tiles comes back by itself, and the tiles stop when it shows", async () => {
    flakyRun(3);                                                  // the first start and its two restarts fail
    const { s, out, video, client } = await connect("retry1");
    const loops = countTiles(client);
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => stops(out).length === 1 && client.tileFrames > 2, "tiles first");
    eq(stops(out), [{ reason: "capture", retryInMs: 100 }]);
    eq(video.length, 0);
    const dimensionsBefore = out.filter((e) => e[0] === "screen-dimensions").length;
    await until(() => video.length >= 3, "video again");
    eq(video[0].isKey, true, "starting with a key frame");
    assert(client.video?.isShowing, "it is the stream now");
    await until(() => out.filter((e) => e[0] === "screen-dimensions").length > dimensionsBefore, "dimensions with the desktop help");
    await sleep(450);                                             // a tile loop sleeps up to 400 ms on a still screen
    const tiles = client.tileFrames;
    await sleep(900);
    eq([client.tileFrames, loops.most], [tiles, 1], "no tiles while video shows, never two loops");
    s.fire("disconnect", "x");
  });

  await withRetries("a retry that fails costs nothing: tiles go on, the next pause is longer, and one comes back after it", async () => {
    flakyRun(6);                                                  // the first start fails, and so does the first retry
    const { s, out, video, client } = await connect("retry2");
    const loops = countTiles(client);
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => stops(out).length === 2, "the retry failed", 6000);
    eq(stops(out), [{ reason: "capture", retryInMs: 100 }, { reason: "capture", retryInMs: 1200 }]);
    const tiles = client.tileFrames;
    await until(() => client.tileFrames > tiles, "tiles went on", 1000);
    eq(video.length, 0);
    await until(() => video.length >= 1, "the second retry shows", 3000);
    eq(loops.most, 1, "one tile loop");
    s.fire("disconnect", "x");
  }, [100, 1200]);

  await test("while a retry has shown nothing, the viewer has tiles: a whole frame is tiles, no desktop help", async () => {
    process.env.VIBE9_DESKTOP_STREAM = pictures;
    const { s, out, client } = await connect("trial");
    await s.fire("start-streaming");
    await until(() => client.tileFrames > 0, "tiles");
    let keys = 0, compared = 0;
    client.tileManager.compareClientTileHashes = async () => { compared++; return { tiles: [] }; };
    client.video = { isShowing: false, requestKey: () => keys++, stop() {}, setRegion() {} };
    client.videoTrial = true;
    await s.fire("request-screen-with-hashes", { tileHashes: [] });
    eq([keys, compared], [0, 1], "tiles answer");
    await s.fire("get-screen-dimensions");
    const dims = out.filter((e) => e[0] === "screen-dimensions").at(-1)[1];
    eq(dims.assist, undefined);
    client.video.isShowing = true;
    await s.fire("request-screen-with-hashes", { tileHashes: [] });
    eq([keys, compared], [1, 1], "once it shows, a key frame");
    client.video = null;
    s.fire("disconnect", "x");
  });

  await withRetries("stop-streaming, a new start or a disconnect ends the waiting retry; a refused capture is never retried", async () => {
    flakyRun(1000);
    const { s, out, client } = await connect("retry3");
    countTiles(client);
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => stops(out).length === 1, "fell back");
    s.fire("stop-streaming");
    const opens = opensSoFar();
    await sleep(250);
    eq([opensSoFar(), client.videoRetryTimer], [opens, null], "nothing tried after stop-streaming");
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => stops(out).length === 2, "fell back again");
    s.fire("disconnect", "x");
    const after = opensSoFar();
    await sleep(250);
    eq(opensSoFar(), after, "nothing tried after a disconnect");
    process.env.VIBE9_DESKTOP_STREAM = denied;
    const second = await connect("retry4");
    countTiles(second.client);
    await second.s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    await until(() => stops(second.out).length === 1, "refused");
    eq([stops(second.out), second.client.videoRetryTimer ?? null], [[{ reason: "permission" }], null]);
    second.s.fire("disconnect", "x");
  });
  fs.rmSync(dir, { recursive: true, force: true });
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
