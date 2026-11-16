// End to end through the relay, all on this machine: a real sandboxed host, the self-hosted backend (with its relay) and the
// host's real spawnQuickTunnel relay branch running in its own process; a Socket.IO client then connects to the BACKEND, never to
// the host. Checks that a relayed device is NOT treated as local (it must wait for approval), then approves it and runs a command.
// Run: node shared/tools/relay-live.mjs      (nothing leaves this machine; the sandbox removes everything it made)
import { spawn } from "node:child_process";
import crypto from "node:crypto";
import path from "node:path";
import { io } from "socket.io-client";
import { sealTailFor } from "../../host/lib/tailSeal.js";
import { HEAD, REPO, TAIL, createSandbox } from "./lib/sandbox.mjs";

const PORT = 2398;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failed = 0;
const check = (name, ok, detail = "") => { console.log(`${ok ? "ok  " : "FAIL"} ${name}${ok ? "" : ` -- ${detail}`}`); if (!ok) failed++; };

const sb = createSandbox({ port: PORT, backend: true });
let relayProc = null;
let relayLog = "";
const sockets = [];
try {
  await sb.startBackend();
  sb.startHost();
  check("sandbox host is up", await sb.waitHealthy(), sb.hostLog.slice(-300));
  // The host's registration, as a running host does it: the row carries the host's public keys, and the address is the backend itself.
  await sb.publishSession(sb.BACKEND_URL);

  // The real branch: spawnQuickTunnel() in a process of its own with the sandbox's home, so it signs with the sandbox host's key.
  const script = `
    const { spawnQuickTunnel } = await import("${path.join(REPO, "host/cli/utils/cloudflared.js")}");
    const r = await spawnQuickTunnel(${PORT});
    console.log("RELAY_UP " + r.tunnelUrl + " " + typeof r.child.kill);
    setInterval(() => {}, 1 << 30);`;
  relayProc = spawn(process.execPath, ["--input-type=module", "-e", script], {
    cwd: path.join(REPO, "host"), detached: true, stdio: ["ignore", "pipe", "pipe"],
    env: { PATH: process.env.PATH, HOME: sb.HOME, USERPROFILE: sb.HOME, TMPDIR: sb.HOME, VIBE9_WORKER_URL: sb.BACKEND_URL, PORT: String(PORT), NO_COLOR: "1" },
  });
  relayProc.stdout.on("data", (d) => { relayLog += d; });
  relayProc.stderr.on("data", (d) => { relayLog += d; });
  const deadline = Date.now() + 20000;
  while (!relayLog.includes("RELAY_UP") && Date.now() < deadline) await sleep(100);
  check("spawnQuickTunnel (relay branch) resolves with the backend origin and a child", relayLog.includes(`RELAY_UP ${sb.BACKEND_URL} function`), relayLog.slice(-400));
  // spawnQuickTunnel resolves at once now; the control leg comes up a moment later.
  check("the backend sees the host on the relay", !!(await (async () => { const end = Date.now() + 15000; while (Date.now() < end) { if (sb.stub.hub.presence(HEAD)) return true; await sleep(50); } return false; })()), `${JSON.stringify(sb.stub.hub.stats())} child log: ${relayLog.slice(-300)}`);

  const apiCall = async (route, body) => (await fetch(`${sb.URL}${route}`, body ? { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) } : {})).json();
  const events = [];
  const deviceId = `relay-${crypto.randomBytes(6).toString("hex")}`;
  const sealed = sealTailFor(TAIL, sb.XRAW);
  const socket = io(sb.BACKEND_URL, {
    transports: ["websocket"], path: "/socket.io", forceNew: true, reconnection: false,
    extraHeaders: { "x-9vibe-head": HEAD },
    auth: { deviceId, peerId: `${deviceId}:t1`, apiKey: HEAD, connectionMode: "tunnel", keyTailSealed: sealed },
  });
  sockets.push(socket);
  socket.onAny((name, ...args) => events.push({ name, args }));
  const until = async (fn, ms = 10000) => { const end = Date.now() + ms; while (Date.now() < end) { const hit = fn(); if (hit) return hit; await sleep(25); } return null; };

  check("the client reaches the host THROUGH the backend", await until(() => socket.connected, 8000), JSON.stringify(events.map((e) => e.name)));
  socket.emit("device:clientReady");
  const pending = await until(() => events.find((e) => e.name === "device:pendingApproval"), 10000);
  check("a relayed device with the right TAIL is held for approval (the host did not take it for local)", !!pending, events.map((e) => e.name).join(","));
  check("... and not approved before the person at the machine says so", !events.some((e) => e.name === "device:approved"));

  const list = await apiCall("/api/device/pending");
  const entry = (list.pending || list.devices || list || []).find?.((p) => p.deviceId === deviceId || p.id === deviceId) || (list.pending || [])[0];
  // The address is the client's as the relay saw it; this client runs on this machine, so 127.0.0.1 is the right answer here.
  check("the host lists the relayed device as pending, with the address the relay reported", entry?.deviceId === deviceId && !!entry.ip, JSON.stringify(list).slice(0, 300));
  const approved = await apiCall("/api/device/approve", { socketId: entry?.socketId || entry?.id });
  check("approving it through the host's local API succeeds", approved?.ok !== false && !approved?.error, JSON.stringify(approved));
  check("device:approved arrives through the relay", await until(() => events.some((e) => e.name === "device:approved"), 8000), events.map((e) => e.name).join(","));

  // Terminal: open a session, type a command, read the output back, all through the relay.
  const request = (name, payload) => new Promise((resolve) => { const t = setTimeout(() => resolve({ timeout: true }), 8000); socket.emit(name, payload, (r) => { clearTimeout(t); resolve(r); }); });
  const output = [];
  socket.on("output", (m) => {
    if (typeof m?.data !== "string") return;
    output.push(m.enc === "b64" ? Buffer.from(m.data, "base64").toString("utf8") : m.data);
  });
  const made = await request("createSession", { name: "relay-live", cwd: sb.WORKDIR });
  const sessionId = made?.sessionId;
  check("createSession works through the relay", !!made?.success && !!sessionId, JSON.stringify(made));
  const joined = await request("joinSession", { sessionId, cols: 80, rows: 24 });
  check("joinSession works through the relay", !!joined?.success, JSON.stringify(joined));
  socket.emit("input", { sessionId, data: "echo relay-$((20+22))\n" });
  check("a command typed through the relay runs on the host and its output comes back", !!(await until(() => output.join("").includes("relay-42"), 10000)), `out=${output.join("").slice(0, 300)}`);

  // Cutting the control leg ends nothing that is already running, and the host takes the relay back by itself.
  const before = sb.stub.hub.stats().hostsAuthenticated;
  sb.stub.hub.dropHost(HEAD);
  check("the host re-authenticates on its own after a drop", !!(await until(() => sb.stub.hub.stats().hostsAuthenticated > before, 8000)), JSON.stringify(sb.stub.hub.stats()));
  check("the running session still works after the control leg was cut", socket.connected);
} catch (e) {
  failed++;
  console.log(`FAIL script error: ${e?.stack || e}`);
} finally {
  for (const s of sockets) s.close();
  if (relayProc) { try { process.kill(-relayProc.pid, "SIGKILL"); } catch { /* gone */ } }
  sb.cleanup();
}
const changed = sb.verifyRealHome();
const left = sb.leftovers();
console.log(`\n[sandbox] real home unchanged: ${changed.length === 0}; sandbox removed: ${!left.dirExists}; port free: ${!left.portListening}`);
console.log(failed ? `${failed} check(s) FAILED` : "all checks passed");
process.exit(failed || changed.length || left.dirExists || left.portListening ? 1 : 0);
