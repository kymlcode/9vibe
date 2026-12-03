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
const { readVideoOffer, findCaptureProgram } = await import("../features/remote/video/startVideo.js");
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
const message = (kind, body) => { const h = Buffer.alloc(5); h.writeUInt32LE(body.length + 1, 0); h[4] = kind; return Buffer.concat([h, body]); };
const event = (o) => message(1, Buffer.from(JSON.stringify(o)));

await test("messages survive any cut, and a stream that is not ours is refused", () => {
  const all = Buffer.concat([event({ event: "started" }), message(2, picture({ key: true, bytes: 5000 })), message(2, picture({ seq: 2 }))]);
  for (const size of [1, 3, 7, 1000, all.length]) {
    const reader = new HelperReader();
    const got = [];
    for (let i = 0; i < all.length; i += size) got.push(...reader.push(all.subarray(i, i + size)));
    eq(got.map((m) => [m.kind, m.body.length]), [[1, 19], [2, 5024], [2, 124]], `cut ${size}`);
  }
  let threw = false;
  try { new HelperReader().push(Buffer.from("not a message at all")); } catch { threw = true; }
  assert(threw, "garbage is refused");
});

await test("the packet header", () => {
  eq(parseVideoHeader(picture({ key: true, seq: 7 })), { codec: "hevc", isKey: true, isRefinement: false, seq: 7, timestamp: 1234.5, width: 2992, height: 1934, hostDelayMs: 15.1 });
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
  constructor(args) {
    super();
    this.args = args;
    this.pid = 1;
    this.stdin = new PassThrough(); this.stdout = new PassThrough(); this.stderr = new PassThrough();
    this.exitCode = null; this.signalCode = null; this.commands = [];
    this.stdin.on("data", (d) => this.commands.push(...String(d).trim().split("\n").map((l) => JSON.parse(l))));
    this.stdin.on("end", () => this.exit(0));
  }
  exit(code) { if (this.exitCode !== null) return; this.exitCode = code; this.emit("exit", code); this.emit("close", code); }
  kill() { this.exit(null); }
  ops(op) { return this.commands.filter((c) => c.op === op); }
}

function rig(overrides = {}, options = {}) {
  const programs = [], sent = [], qualities = [], failures = [];
  const state = { accept: true, open: true, monitorChecks: 0, learned: undefined };
  const streamer = new VideoStreamer({
    binary: "/program", bounds: "0,0,1000,500", codec: "hevc", maxFps: 60, mode: "auto",
    config: { ...REMOTE_CONFIG.video, firstPictureMs: 300, resendMs: 20, keyEveryMs: 40, killAfterMs: 50, restartPausesMs: [10, 20], minStartIntervalMs: 0, ...overrides },
    send: (p) => { if (state.accept) sent.push(parseVideoHeader(p)); return state.accept; },
    isOpen: () => state.open, onMonitorCheck: () => state.monitorChecks++, onLearned: (l) => { state.learned = l; },
    onQuality: (q) => qualities.push(q), onFail: (r) => failures.push(r),
    spawnProcess: (binary, args) => { const p = new FakeProgram(args); programs.push(p); return p; },
    ...options
  });
  streamer.start();
  return { streamer, programs, sent, qualities, failures, state };
}

await test("pictures are numbered by the host and credits follow the acknowledgements", async () => {
  const { streamer, programs, sent, qualities } = rig({}, { learned: { bitrate: 8_000_000 } });
  const p = programs[0];
  assert(p.args.join(" ").includes("--bounds 0,0,1000,500 --codec hevc") && p.args.join(" ").endsWith("--credits 3"), p.args.join(" "));
  p.stdout.write(message(2, picture({ key: true, seq: 91 })));
  p.stdout.write(message(2, picture({ seq: 92 })));
  await until(() => sent.length === 2, "two pictures");
  eq(sent.map((s) => s.seq), [1, 2]);
  await until(() => p.ops("credit").length > 0, "credit");
  const before = p.ops("credit").reduce((n, c) => n + c.n, 0);
  for (let i = 0; i < 4; i++) p.stdout.write(message(2, picture()));
  await until(() => sent.length === 6, "six pictures");
  streamer.ack(6);
  await until(() => p.ops("credit").reduce((n, c) => n + c.n, 0) > before, "credit after the ack");
  for (const bad of [undefined, null, "2", 2.5, -1, 0, 99, NaN]) streamer.ack(bad);
  eq(qualities[0], { mode: "auto", tier: "ultra", outputScale: 1, jpegQuality: 0, rttMs: null, codec: "hevc", bitrate: 8000000, fps: 60 });
  streamer.setMode("smooth");
  await until(() => p.ops("tune").length === 1, "tune");
  eq(p.ops("tune")[0], { op: "tune", bitrate: 2000000, scale: 0.42, fps: 60 });
  eq(qualities.at(-1).tier, "smooth");
  streamer.stop();
  await until(() => p.exitCode !== null, "the program ends");
  eq(p.ops("stop").length, 1);
});

await test("after a picture the connection did not take, nothing goes out until a key frame", async () => {
  const { streamer, programs, sent, state } = rig();
  const p = programs[0];
  p.stdout.write(message(2, picture({ key: true })));
  await until(() => sent.length === 1, "first");
  state.accept = false;
  p.stdout.write(message(2, picture()));
  await until(() => p.ops("key").length === 1, "a key frame is asked for");
  state.accept = true;
  p.stdout.write(message(2, picture()));
  p.stdout.write(message(2, picture({ key: true })));
  p.stdout.write(message(2, picture()));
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

await test("a program that ends is started again; after that the caller is told once", async () => {
  const { programs, failures, sent, streamer, state } = rig();
  programs[0].stdout.write(message(2, picture({ key: true })));
  await until(() => sent.length === 1, "first");
  programs[0].exit(4);
  eq([programs.length, state.monitorChecks], [1, 1], "first it is looked whether the display changed");
  await until(() => programs.length === 2, "second program");
  programs[1].stdout.write(message(2, picture()));
  programs[1].stdout.write(message(2, picture({ key: true })));
  await until(() => sent.length === 2, "goes on");
  eq(sent.map((s) => [s.seq, s.isKey]), [[1, true], [2, true]], "the numbering goes on, from a key frame");
  programs[1].exit(4);
  await until(() => programs.length === 3, "third program");
  programs[2].exit(4);
  eq(failures, ["exit 4"]);
  await sleep(60);
  eq(programs.length, 3);
  streamer.stop();
});

await test("the display that was lost is replaced by the one that is current when the program starts again", async () => {
  const { programs, sent, streamer, failures } = rig({}, { onMonitorCheck: () => streamer.setBounds("0,0,1728,1117") });
  programs[0].stdout.write(message(2, picture({ key: true })));
  await until(() => sent.length === 1, "first");
  programs[0].exit(4);
  await until(() => programs.length === 2, "second program");
  assert(programs[1].args.includes("0,0,1728,1117"), programs[1].args.join(" "));
  await sleep(40);
  eq([programs.length, failures], [2, []], "one start for both reasons");
  streamer.stop();
});

await test("a program that never showed anything gets one more try; one the person stopped gets none", async () => {
  const a = rig();
  a.programs[0].exit(4);
  await until(() => a.programs.length === 2, "second program");
  a.programs[1].exit(4);
  eq(a.failures, ["exit 4"]);
  const b = rig();
  b.programs[0].stdout.write(message(2, picture({ key: true })));
  b.programs[0].stdout.write(event({ event: "error", code: "user-stopped", message: "The user stopped the stream" }));
  await sleep(10);
  b.programs[0].exit(4);
  await sleep(40);
  eq([b.failures, b.programs.length], [["user-stopped: The user stopped the stream"], 1]);
});

await test("a program that does not answer a request for a key frame is replaced, unless it waits for the viewer", async () => {
  const { programs, sent, streamer } = rig({ firstPictureMs: 60, firstCredits: 2 });
  programs[0].stdout.write(message(2, picture({ key: true })));
  await until(() => sent.length === 1, "first");
  await sleep(100);
  eq(programs.length, 1, "a still screen is no reason");
  streamer.requestKey();
  await until(() => programs.length === 2, "second program");
  programs[1].stdout.write(message(2, picture({ key: true, bytes: 5_000_000 })));
  await until(() => sent.length === 2, "a huge one");
  streamer.rate.unused = 0;                                    // the byte window is full, so nothing more was granted
  streamer.requestKey();
  await sleep(150);
  eq(programs.length, 2);
  streamer.stop();
});

await test("a program that cannot be started at all: told, no timers left", async () => {
  const thrown = rig({}, { spawnProcess: () => { throw Object.assign(new Error("x"), { code: "EBADARCH" }); } });
  eq(thrown.failures, ["spawn: EBADARCH"]);
  const noPipes = rig({}, { spawnProcess: () => { const c = new EventEmitter(); setTimeout(() => c.emit("error", Object.assign(new Error("x"), { code: "EMFILE" })), 5); return c; } });
  eq(noPipes.failures, ["spawn: no pipes"]);
  await sleep(20);
  for (const r of [thrown, noPipes]) {
    eq([r.streamer.ended, r.streamer.monitorTimer, r.streamer.timers.size, r.failures.length], [true, undefined, 0, 1]);
    r.streamer.requestKey(); r.streamer.ack(1); r.streamer.setMode("smooth"); r.streamer.setBounds("1,1,1,1"); r.streamer.stop();
  }
});

await test("the carrier is gone, not just busy: the caller is told instead of trying forever", async () => {
  const { programs, failures, sent, state } = rig();
  programs[0].stdout.write(message(2, picture({ key: true })));
  await until(() => sent.length === 1, "first");
  state.accept = state.open = false;
  programs[0].stdout.write(message(2, picture()));
  await until(() => failures.length === 1, "told");
  eq(failures, ["connection"]);
});

await test("the first picture is small; what its ack teaches is used at once and by the next stream", async () => {
  let t = 0;
  const a = rig({}, { now: () => t });
  const p = a.programs[0];
  assert(p.args.join(" ").includes("--bitrate 2000000 --scale 0.5 "), p.args.join(" "));
  p.stdout.write(message(2, picture({ key: true, bytes: 60_000 })));
  await until(() => a.sent.length === 1, "first");
  t = 1600;                                                     // 60 KB in 1.6 s: 300 kbit/s
  a.streamer.ack(1);
  await until(() => p.ops("tune").length === 1, "tune");
  eq(p.ops("tune")[0], { op: "tune", bitrate: 400_000, scale: 0.4, fps: 30 });
  a.streamer.stop();
  eq(a.state.learned, { bitrate: 400_000 });
  const b = rig({}, { learned: a.state.learned });
  assert(b.programs[0].args.join(" ").includes("--bitrate 400000 --scale 0.4 --fps 30"), b.programs[0].args.join(" "));
  b.streamer.stop();
  const c = rig({}, { now: () => t });
  c.programs[0].stdout.write(message(2, picture({ key: true, bytes: 60_000 })));
  await until(() => c.sent.length === 1, "first");
  t += 40;
  c.streamer.ack(1);
  await until(() => c.programs[0].ops("tune").length === 1, "tune");
  eq(c.programs[0].ops("tune")[0], { op: "tune", bitrate: 8_000_000, scale: 1, fps: 60 });
  c.streamer.stop();
  const d = rig({}, { mode: "high", now: () => t });
  assert(d.programs[0].args.join(" ").includes("--bitrate 2000000 --scale 0.8 "), d.programs[0].args.join(" "));
  d.programs[0].stdout.write(message(2, picture({ key: true, bytes: 60_000 })));
  await until(() => d.sent.length === 1, "first");
  t += 40;
  d.streamer.ack(1);
  await until(() => d.programs[0].ops("tune").length === 1, "a fixed size still gets its bitrate");
  eq(d.programs[0].ops("tune")[0], { op: "tune", bitrate: 8_000_000, scale: 0.8, fps: 60 });
  d.streamer.stop();
});

await test("no permission, no picture, no program: the caller is told, with the reason", async () => {
  const a = rig();
  a.programs[0].stdout.write(event({ event: "error", code: "permission", message: "Screen Recording is not allowed" }));
  await sleep(10);
  a.programs[0].exit(3);
  eq(a.failures, ["permission: Screen Recording is not allowed"]);
  eq(a.programs.length, 1, "not started again");
  const b = rig({ firstPictureMs: 40 });
  await until(() => b.failures.length === 1, "timeout");
  eq(b.failures, ["no picture"]);
  await until(() => b.programs[0].exitCode !== null, "and the program ends");
  const c = rig();
  c.programs[0].emit("error", Object.assign(new Error("x"), { code: "ENOENT" }));
  c.programs[0].exit(-2);
  eq(c.failures, ["spawn: ENOENT"]);
  const d = rig();
  d.programs[0].stdout.write("this is not our program, it just prints text");
  await until(() => d.failures.length === 1, "garbage");
  assert(d.failures[0].startsWith("protocol"), d.failures[0]);
});

await test("another display restarts the program with its rectangle; the same one does not", async () => {
  const { streamer, programs, failures } = rig();
  eq(streamer.setBounds("0,0,1000,500"), false);
  eq(programs.length, 1);
  eq(streamer.setBounds("-1920,0,1920,1080"), true);
  eq(programs.length, 2);
  assert(programs[1].args.includes("-1920,0,1920,1080"));
  await until(() => programs[0].exitCode !== null, "the old one ends");
  await sleep(10);
  eq(failures, []);
  streamer.stop();
});

await test("choosing displays quickly starts one program for the last choice, and nothing of the old one goes out", async () => {
  const { streamer, programs, sent } = rig({ minStartIntervalMs: 60 });
  programs[0].stdout.write(message(2, picture({ key: true })));
  await until(() => sent.length === 1, "first");
  for (let i = 1; i <= 8; i++) streamer.setBounds(`${i},0,1000,500`);
  programs[0].stdout.write(message(2, picture()));
  await until(() => programs.length === 2, "second program");
  await sleep(90);
  eq([programs.length, sent.length], [2, 1]);
  assert(programs[1].args.includes("8,0,1000,500"), programs[1].args.join(" "));
  streamer.stop();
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
  const pictures = script("pictures.cjs", `
    const pic = (key) => { const b = Buffer.alloc(24 + 50); b[0] = 1; b[1] = 2; b[2] = key ? 1 : 0; const h = Buffer.alloc(5); h.writeUInt32LE(b.length + 1, 0); h[4] = 2; return Buffer.concat([h, b]); };
    process.stdout.write(pic(true));
    setInterval(() => process.stdout.write(pic(false)), 10);
    process.stdin.resume().on("end", () => process.exit(0));`);
  const refused = (code) => script(`${code}.cjs`, `
    const body = Buffer.from(JSON.stringify({ event: "error", code: "${code}", message: "no" })); const h = Buffer.alloc(5); h.writeUInt32LE(body.length + 1, 0); h[4] = 1;
    process.stdout.write(Buffer.concat([h, body]), () => process.exit(3));`);

  const denied = refused("permission"), stoppedByUser = refused("user-stopped");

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
  const pid = (client) => client.video?.child?.pid;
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
    const first = pid(client);
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    const second = pid(client);
    assert(first !== second, "a second start replaces the program");
    await until(() => !alive(first), "the first program ends");
    s.fire("stop-streaming");
    await until(() => !alive(second), "stop-streaming ends the program");
    assert(client.video === null);
    await s.fire("start-streaming", { video: { codecs: ["hevc"] } });
    const third = pid(client);
    s.fire("disconnect", "x");
    await until(() => !alive(third), "disconnect ends the program");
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
    const program = pid(client);
    await s.fire("select_monitor", { index: 0 });
    await s.fire("request-screen-with-hashes", { tileHashes: [] });
    await s.fire("request-screen");
    eq([keys, pid(client) === program], [3, true]);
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
  fs.rmSync(dir, { recursive: true, force: true });
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
