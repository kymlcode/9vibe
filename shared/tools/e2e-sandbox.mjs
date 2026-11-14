// Sandboxed end-to-end run: real host process + a Node reference client speaking the real protocol.
// usage: node shared/tools/e2e-sandbox.mjs [--port 2399] [--swift-cli <path to vibe-protocol-cli>] [--trace out.json]
//
// What it protects:
//  * HOME is a fresh temp dir, so everything the host writes (state, hooks, daemon, browser profiles) lands there;
//  * the host gets a minimal environment, a dead worker URL and remote access OFF (no tunnel, no signaling);
//  * the real home's AI-tool configs are fingerprinted before and after, and the run FAILS if any changed;
//  * the host, its PTY daemon and anything else running from the temp dir are killed at the end;
//  * it refuses to start if the chosen port is already taken (so it can never talk to someone else's host).
import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { io } from "socket.io-client";
import { sealTailFor, hostFp2Of } from "../../host/lib/tailSeal.js";

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, "../..");
const argv = process.argv.slice(2);
const opt = (k, d = null) => { const i = argv.indexOf(k); return i > -1 ? argv[i + 1] : d; };
const PORT = Number(opt("--port", 2399));
const SWIFT_CLI = opt("--swift-cli");
const TRACE_OUT = opt("--trace");
const URL = `http://127.0.0.1:${PORT}`;

// ---- fixtures -------------------------------------------------------------------------------
const KEY = "sk-abcd1234-qrstuvwx-mnpqrstu";      // HEAD = sk-abcd1234-qrstuvwx, TAIL = mnpqrstu
const HEAD = "sk-abcd1234-qrstuvwx";
const TAIL = "mnpqrstu";
const results = [];
const trace = [];
const check = (name, ok, detail = "") => { results.push({ name, ok: !!ok, detail }); console.log(`${ok ? "  PASS" : "  FAIL"}  ${name}${ok || !detail ? "" : "  -> " + detail}`); return !!ok; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ---- real-home guard --------------------------------------------------------------------------
const REAL = os.homedir();
const WATCH = [".claude.json", ".claude/settings.json", ".codex/config.toml", ".codex/hooks.json", ".cursor/mcp.json",
  ".cursor/hooks.json", ".config/opencode/opencode.json", ".config/opencode/plugin/nineRemoteNotify.js",
  ".config/opencode/plugin/vibe9Notify.js", ".gemini/config/hooks.json"];
const fingerprint = () => Object.fromEntries(WATCH.map((rel) => {
  const p = path.join(REAL, rel);
  try { return [rel, crypto.createHash("sha256").update(fs.readFileSync(p)).digest("hex")]; } catch { return [rel, null]; }
}));
const realBefore = fingerprint();
const realDotDirsBefore = [".9vibe"].map((d) => [d, fs.existsSync(path.join(REAL, d))]);

// ---- sandbox ------------------------------------------------------------------------------------
if (spawnSync("lsof", ["-nP", `-iTCP:${PORT}`, "-sTCP:LISTEN"]).stdout.toString().trim()) {
  console.error(`port ${PORT} is already in use; refusing to run (pick another with --port)`); process.exit(2);
}
const HOME = fs.mkdtempSync("/tmp/vibe9-e2e-");   // short path: unix socket paths are limited to ~104 bytes
const STATE = path.join(HOME, ".9vibe");
fs.mkdirSync(path.join(STATE, "config"), { recursive: true });
const ed = crypto.generateKeyPairSync("ed25519"), x = crypto.generateKeyPairSync("x25519");
const der = (k, t) => k.export({ type: t, format: "der" });
fs.writeFileSync(path.join(STATE, "config", "hostKey.json"), JSON.stringify({
  privateKey: der(ed.privateKey, "pkcs8").toString("base64"), publicKey: der(ed.publicKey, "spki").toString("base64"),
  x25519PrivateKey: der(x.privateKey, "pkcs8").toString("base64"), x25519PublicKey: der(x.publicKey, "spki").toString("base64"),
}));
const EDRAW = der(ed.publicKey, "spki").subarray(-32).toString("base64");
const XRAW = der(x.publicKey, "spki").subarray(-32).toString("base64");
fs.writeFileSync(path.join(STATE, "keys.json"), JSON.stringify({ machineId: "abcd1234", key: KEY, name: "Default", createdAt: new Date().toISOString() }));
fs.writeFileSync(path.join(STATE, "config", "settings.json"), JSON.stringify({ remoteEnabled: false, autoApprove: false, autoIntegrations: false }));
const WORKDIR = path.join(HOME, "work"); fs.mkdirSync(WORKDIR);

let host = null; let hostLog = "";
function startHost() {
  const env = { PATH: process.env.PATH, HOME, USERPROFILE: HOME, TMPDIR: HOME, LANG: "en_US.UTF-8", SHELL: "/bin/sh", TERM: "xterm-256color",
    PORT: String(PORT), VIBE9_WORKER_URL: "http://127.0.0.1:9", VIBE9_AUTO_INTEGRATIONS: "0", NO_COLOR: "1" };
  host = spawn(process.execPath, ["index.js"], { cwd: path.join(repo, "host"), env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
  const keep = (d) => { hostLog += d; if (hostLog.length > 100_000) hostLog = hostLog.slice(-50_000); };
  host.stdout.on("data", keep); host.stderr.on("data", keep);
}
async function waitHealthy(ms = 20000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { try { const r = await fetch(`${URL}/api/health`); if (r.ok) return true; } catch { /* not up yet */ } await sleep(200); }
  return false;
}
function cleanup() {
  if (host) { try { process.kill(-host.pid, "SIGTERM"); } catch { /* gone */ } }
  spawnSync("pkill", ["-TERM", "-f", "--", HOME], { stdio: "ignore" });
  spawnSync("sleep", ["1"]); spawnSync("pkill", ["-9", "-f", "--", HOME], { stdio: "ignore" });
  try { fs.rmSync(HOME, { recursive: true, force: true }); } catch { /* best effort */ }
}

// ---- reference client -----------------------------------------------------------------------------
const summarize = (v, d = 0) => {
  if (Buffer.isBuffer(v)) return { bytes: v.length, utf8: v.toString("utf8").slice(0, 60) };
  if (v instanceof ArrayBuffer) return { bytes: v.byteLength };
  if (typeof v === "string") return v.length > 80 ? v.slice(0, 80) + `…(${v.length})` : v;
  if (Array.isArray(v)) return d > 3 ? "[…]" : v.slice(0, 8).map((x) => summarize(x, d + 1));
  if (v && typeof v === "object") return d > 3 ? "{…}" : Object.fromEntries(Object.entries(v).slice(0, 14).map(([k, x]) => [k, summarize(x, d + 1)]));
  return v;
};
function connect(label, auth) {
  const events = []; const t0 = Date.now();
  const socket = io(URL, { transports: ["websocket"], path: "/socket.io", forceNew: true, reconnection: false, auth });
  socket.onAny((name, ...args) => { events.push({ name, args }); trace.push({ label, t: Date.now() - t0, dir: "in", name, args: summarize(args) }); });
  socket.on("connect_error", (e) => events.push({ name: "connect_error", args: [e.message] }));
  const c = {
    socket, events, label,
    async until(fn, ms = 8000) { const end = Date.now() + ms; while (Date.now() < end) { const hit = fn(events); if (hit) return hit; await sleep(25); } return null; },
    has: (name) => events.some((e) => e.name === name),
    find: (name, pred = () => true) => events.find((e) => e.name === name && pred(...e.args)),
    emit(name, ...args) { trace.push({ label, t: Date.now() - t0, dir: "out", name, args: summarize(args) }); socket.emit(name, ...args); },
    ack: (name, payload, ms = 8000) => new Promise((resolve) => {
      const timer = setTimeout(() => resolve({ timeout: true }), ms);
      trace.push({ label, t: Date.now() - t0, dir: "out", name, args: summarize(payload), ack: true });
      const cb = (res) => { clearTimeout(timer); trace.push({ label, t: Date.now() - t0, dir: "ack", name, args: summarize(res) }); resolve(res); };
      payload === undefined ? socket.emit(name, cb) : socket.emit(name, payload, cb);
    }),
    close() { try { socket.close(); } catch { /* closed */ } },
  };
  return c;
}
const newDevice = () => `e2e-${crypto.randomBytes(6).toString("hex")}`;
const authWith = (deviceId, extra = {}) => ({ deviceId, peerId: `${deviceId}:t1`, apiKey: HEAD, connectionMode: "local", ...extra });
const sealedNode = () => sealTailFor(TAIL, XRAW);

// ---- scenarios -------------------------------------------------------------------------------------
// Observed order (see shared/protocol.md 6b): terminal:ready is sent as soon as the session is built, BEFORE the
// client announces itself; device:approved, the full srvCaps, serverInfo and tunnel:updated follow device:clientReady.
async function admitted(c, label) {
  await c.until(() => c.socket.connected, 5000);
  c.emit("device:clientReady");
  const ok = await c.until((ev) => ev.some((e) => e.name === "terminal:ready") && ev.some((e) => e.name === "device:approved") && ev.some((e) => e.name === "tunnel:updated"), 10000);
  check(`${label}: terminal:ready, device:approved and tunnel:updated all arrive`, ok, `events: ${c.events.map((e) => e.name).join(",")}`);
  return !!ok;
}

async function run() {
  startHost();
  const up = await waitHealthy();
  check("host starts and answers /api/health on the sandbox port", up, hostLog.slice(-400));
  if (!up) return;

  // 1. wrong tail is refused with the documented reason, then the socket is closed
  {
    const c = connect("wrong-tail", authWith(newDevice(), { keyTail: "zzzzzzzz" }));
    const rej = await c.until((ev) => ev.find((e) => e.name === "device:tailRejected"), 10000);
    check("wrong plain tail -> device:tailRejected {reason:'mismatch'}", rej && rej.args[0]?.reason === "mismatch", JSON.stringify(rej?.args));
    check("... and the host closes the connection", !!(await c.until(() => !c.socket.connected, 5000)));
    check("... and never says approved", !c.has("device:approved"));
    c.close();
  }

  // 2. correct plain tail from loopback: admitted for this run
  const devA = newDevice();
  const A = connect("plain-tail", authWith(devA, { keyTail: TAIL }));
  const okA = await admitted(A, "plain tail");
  const capsAll = A.events.filter((e) => e.name === "srvCaps").map((e) => e.args[0]);
  check("srvCaps arrives twice: first {env2:1}, after clientReady {env2:1, fragCtl:1}",
    capsAll.length >= 2 && capsAll[0]?.env2 === 1 && capsAll[0]?.fragCtl === undefined && capsAll.at(-1)?.env2 === 1 && capsAll.at(-1)?.fragCtl === 1, JSON.stringify(capsAll));
  const order = A.events.map((e) => e.name);
  const idx = (n) => order.indexOf(n);
  check("order: terminal:ready < device:approved < tunnel:updated", idx("terminal:ready") >= 0 && idx("device:approved") > idx("terminal:ready") && idx("tunnel:updated") > idx("device:approved"), order.join(" > "));
  const tun = A.find("tunnel:updated")?.args[0];
  check("tunnel:updated carries {status, tunnelUrl, localIp}", tun && "status" in tun && "tunnelUrl" in tun && /:\d+$/.test(tun.localIp || ""), JSON.stringify(tun));
  const info = A.find("serverInfo")?.args[0];
  check("serverInfo carries version, platform, daemonMode", info && info.version && info.platform && typeof info.daemonMode === "boolean", JSON.stringify(info && { version: info.version, platform: info.platform, daemonMode: info.daemonMode }));

  // 3. sealed tail by the Node implementation (what the web client does)
  {
    const c = connect("sealed-node", authWith(newDevice(), { keyTailSealed: sealedNode() }));
    await admitted(c, "sealed tail (Node)"); c.close();
  }

  // 4. sealed tail produced by the SWIFT implementation, opened by the real host
  if (SWIFT_CLI) {
    const r = spawnSync(SWIFT_CLI, ["seal", XRAW, TAIL], { encoding: "utf8" });
    let sealed = null; try { sealed = JSON.parse(r.stdout); } catch { /* checked below */ }
    check("swift CLI produced a sealed tail {epk,iv,ct}", sealed && sealed.epk && sealed.iv && sealed.ct, r.stderr);
    if (sealed) { const c = connect("sealed-swift", authWith(newDevice(), { keyTailSealed: sealed })); await admitted(c, "sealed tail (SWIFT -> real host)"); c.close(); }
    // Negative control: same Swift code, upstream's HKDF info. If the host accepted this, the checks above would prove nothing.
    const bad = JSON.parse(spawnSync(SWIFT_CLI, ["seal", XRAW, TAIL, "9remote-tail-seal-v1"], { encoding: "utf8" }).stdout || "null");
    if (bad) {
      const c = connect("sealed-swift-wrong-info", authWith(newDevice(), { keyTailSealed: bad }));
      const rej = await c.until((ev) => ev.find((e) => e.name === "device:tailRejected"), 10000);
      check("negative control: Swift seal with the WRONG info string -> device:tailRejected {reason:'seal-unreadable'}", rej && rej.args[0]?.reason === "seal-unreadable", JSON.stringify(rej?.args));
      check("... and not approved", !c.has("device:approved") && !c.has("terminal:ready"));
      c.close();
    }
    const f = spawnSync(SWIFT_CLI, ["fp2", EDRAW, XRAW], { encoding: "utf8" }).stdout.trim();
    check("fp2: Swift agrees with the host implementation", f === hostFp2Of(EDRAW, XRAW), `swift=${f} node=${hostFp2Of(EDRAW, XRAW)}`);
  }

  // 5. no tail in the handshake: held for the 20 s proof deadline. Over the WS carrier a tail sent LATER on the open
  //    channel is NOT honoured (the handler only exists for RTC / admitted sockets), so the deadline still fires.
  {
    const c = connect("no-tail", authWith(newDevice()));
    await c.until(() => c.socket.connected, 5000);
    c.emit("device:clientReady");
    await sleep(1500);
    check("no tail -> held: not approved, not rejected, no session", !c.has("device:approved") && !c.has("device:tailRejected") && !c.has("terminal:ready"), c.events.map((e) => e.name).join(","));
    c.emit("device:tailProof", { keyTailSealed: sealedNode() });
    const rej = await c.until((ev) => ev.find((e) => e.name === "device:tailRejected"), 30000);
    check("WS: a tail sent on the channel is ignored; the 20 s deadline ends in {reason:'proof-timeout'}", rej && rej.args[0]?.reason === "proof-timeout", JSON.stringify(rej?.args) + " | " + c.events.map((e) => e.name).join(","));
    check("... and never approved or pending", !c.has("device:approved") && !c.has("device:pendingApproval"));
    c.close();
  }

  // 6. not admitted -> any other event is refused
  {
    const c = connect("no-session", authWith(newDevice()));
    await c.until(() => c.socket.connected, 5000);
    const res = await c.ack("getSessions", undefined, 2500);
    check("before admission, getSessions gets no answer (blocked)", res?.timeout === true, JSON.stringify(res)?.slice(0, 100));
    c.close();
  }

  if (!okA) return;
  // 7. terminal on the admitted device
  const shells = await A.ack("getShells");
  // getShellList() only enumerates shells on Windows; elsewhere the host uses $SHELL (resolveShell) and the list is empty.
  check("getShells -> {platform, shells[]} (empty list off Windows)", typeof shells?.platform === "string" && Array.isArray(shells.shells), JSON.stringify(shells)?.slice(0, 120));
  const before = await A.ack("getSessions");
  check("getSessions -> [] on a fresh host", Array.isArray(before) && before.length === 0, JSON.stringify(before)?.slice(0, 120));
  const created = await A.ack("createSession", { name: "e2e", cwd: WORKDIR });
  check("createSession -> {success:true, sessionId}", created?.success === true && /^session-\d+$/.test(created.sessionId || ""), JSON.stringify(created)?.slice(0, 160));
  const sid = created?.sessionId; if (!sid) return;
  // The client opts into binary terminal output with `caps {binOut:true}`; without it the host sends base64 strings.
  A.emit("caps", { binOut: true });
  await sleep(150);
  const joined = await A.ack("joinSession", { sessionId: sid, cols: 100, rows: 30 });
  // Daemon-backed sessions answer {success,name,cwd,total,replaySize}; only the non-daemon path adds `seq`.
  check("joinSession (daemon) -> {success:true, name, cwd, total, replaySize}", joined?.success === true && Number.isInteger(joined.total) && Number.isInteger(joined.replaySize) && joined.seq === undefined, JSON.stringify(joined)?.slice(0, 160));

  A.emit("input", { sessionId: sid, data: "echo VIBE_E2E_$((6*7))\n" });
  const out = () => A.events.filter((e) => e.name === "output" && e.args[0]?.sessionId === sid).map((e) => e.args[0]);
  const bytesOf = (o) => (Buffer.isBuffer(o.data) ? o.data : Buffer.from(String(o.data), o.enc === "b64" ? "base64" : "utf8"));
  const text = () => out().map((o) => bytesOf(o).toString("utf8")).join("");
  await A.until(() => text().includes("VIBE_E2E_42"), 10000);
  check("input -> the shell ran it: output contains 'VIBE_E2E_42'", text().includes("VIBE_E2E_42"), text().slice(-200));
  const live = out().filter((o) => o.replay !== true && Number.isInteger(o.seq));
  const seqs = live.map((o) => o.seq);
  check("after caps {binOut:true}: live output is enc:'bin' with Buffer data", live.length > 0 && live.every((o) => o.enc === "bin" && Buffer.isBuffer(o.data)), JSON.stringify(live[0] && { enc: live[0].enc, t: typeof live[0].data }));
  check("live seq numbers are contiguous (+1 each)", seqs.length > 0 && seqs.every((s, i) => i === 0 || s === seqs[i - 1] + 1), seqs.join(","));

  A.emit("resize", { sessionId: sid, cols: 90, rows: 25 });
  const peek = await A.ack("peekSeq", { sessionId: sid });
  check("peekSeq -> {seq} >= last live seq", Number.isInteger(peek?.seq) && peek.seq >= Math.max(...seqs), JSON.stringify(peek));

  // gap recovery: ask for the first live chunk again, expect the identical bytes flagged gap:true
  if (seqs.length) {
    const want = seqs[0];
    const original = bytesOf(live[0]).toString("base64");
    A.emit("requestGap", { sessionId: sid, fromSeq: want, toSeq: want });
    const gap = await A.until((ev) => ev.find((e) => e.name === "output" && e.args[0]?.gap === true && e.args[0]?.seq === want), 5000);
    check("requestGap re-sends the same chunk with gap:true and the same bytes", gap && bytesOf(gap.args[0]).toString("base64") === original,
      JSON.stringify(summarize(gap?.args)));
    check("... gap chunks keep the chunk's own enc ('b64' or 'bin')", gap && ["b64", "bin"].includes(gap.args[0].enc), gap?.args[0]?.enc);
  }

  // 8. reconnect as the same device: replay + resumed seq
  A.close(); await sleep(500);
  const A2 = connect("reconnect", authWith(devA, { keyTail: TAIL }));
  if (await admitted(A2, "reconnect (same deviceId)")) {
    const sessions = await A2.ack("getSessions");
    check("session survived the reconnect (getSessions lists it)", Array.isArray(sessions) && sessions.some((s) => s.id === sid), JSON.stringify(sessions)?.slice(0, 160));
    // This connection never announced binOut, so it must get base64 strings (and the same bytes the first one saw).
    const j2 = await A2.ack("joinSession", { sessionId: sid, cols: 100, rows: 30 });
    check("rejoin -> success with replaySize > 0 (scrollback exists)", j2?.success === true && j2.replaySize > 0 && j2.total >= j2.replaySize, JSON.stringify(j2));
    const replay = await A2.until((ev) => ev.find((e) => e.name === "output" && e.args[0]?.replay === true), 5000);
    check("rejoin replays scrollback (output with replay:true)", !!replay && String(replay.args[0].data).length > 0);
    check("... without caps the replay is enc:'b64' strings", !!replay && replay.args[0].enc === "b64" && typeof replay.args[0].data === "string", JSON.stringify(summarize(replay?.args)));
    const replayText = A2.events.filter((e) => e.name === "output" && e.args[0]?.replay === true).map((e) => bytesOf(e.args[0]).toString("utf8")).join("");
    check("... and the replay contains what was typed before (VIBE_E2E_42)", replayText.includes("VIBE_E2E_42"), replayText.slice(-160));
    const peek2 = await A2.ack("peekSeq", { sessionId: sid });
    check("peekSeq after reconnect >= last seq before the disconnect", Number.isInteger(peek2?.seq) && peek2.seq >= Math.max(...seqs), JSON.stringify(peek2));
    const del = await A2.ack("deleteSession", sid);
    check("deleteSession acknowledges", del !== undefined && del?.timeout !== true, JSON.stringify(del)?.slice(0, 100));
  }
  A2.close();
}

let failed = false;
try { await run(); } catch (e) { check("script ran without an unexpected exception", false, e?.stack || String(e)); }
finally {
  cleanup();
  const after = fingerprint();
  const changed = WATCH.filter((p) => realBefore[p] !== after[p]);
  check("REAL home: none of the AI-tool config files changed", changed.length === 0, changed.join(", "));
  for (const [d, was] of realDotDirsBefore) check(`REAL home: ~/${d} was not created`, was || !fs.existsSync(path.join(REAL, d)));
  check("sandbox directory removed", !fs.existsSync(HOME));
  check("nothing of ours still listening on the sandbox port", !spawnSync("lsof", ["-nP", `-iTCP:${PORT}`, "-sTCP:LISTEN"]).stdout.toString().trim());
  const bad = results.filter((r) => !r.ok);
  console.log(`\n${results.length - bad.length}/${results.length} checks passed`);
  if (TRACE_OUT) fs.writeFileSync(TRACE_OUT, JSON.stringify(trace, null, 1));
  failed = bad.length > 0;
}
process.exit(failed ? 1 : 0);
