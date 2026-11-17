// A real host for a real phone, without touching the real machine: the CLI's own `start` path (key, session, relay, pairing code)
// runs inside a throw-away sandbox (temp HOME, RANDOM key, loopback only) and connects out to the real backend and relay.
// usage: node shared/tools/phone-test-host.mjs [--backend https://9vibe.cc] [--minutes 120]
// Prints one JSON line per event on stdout (ready / pending / approved / stopped). The ready line carries the full pairing code on
// purpose: it is what the host would show its person on screen. Diagnosis: DEBUG=engine* and PHONETEST_CHILD_LOG=<file> keep the CLI's output.
// Stop it with SIGTERM or SIGINT; it also stops
// by itself after --minutes. On stop it says goodbye to the backend, deletes its throw-away session there, removes the sandbox
// and reports whether the real home changed. Nothing is approved here: approve a pending device with the host's local API:
//   curl -s -X POST http://127.0.0.1:2308/api/device/approve -H 'Content-Type: application/json' -d '{"socketId":"<from the pending event>"}'
import { spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { REPO, createSandbox } from "./lib/sandbox.mjs";

const PORT = 2308;                     // the CLI's own fixed port (host/lib/constants.js SERVER_PORT)
const argv = process.argv.slice(2);
const opt = (name, fallback) => { const i = argv.indexOf(name); return i > -1 ? argv[i + 1] : fallback; };
const BACKEND = opt("--backend", "https://9vibe.cc");
const MINUTES = Number(opt("--minutes", "120"));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const emit = (event, data = {}) => console.log(JSON.stringify({ event, at: new Date().toISOString(), ...data }));
const local = (route, init) => fetch(`http://127.0.0.1:${PORT}${route}`, { ...init, signal: AbortSignal.timeout(5000) });

let sb;
try { sb = createSandbox({ port: PORT }); } catch (e) { console.error(e.message); process.exit(2); }

// A random identity, not the fixture one: this host is reachable from the internet through the relay.
const machineId = crypto.randomBytes(4).toString("hex");
const { generateApiKeyV2, headOf } = await import(path.join(REPO, "host/cli/utils/apiKey.js"));
const key = generateApiKeyV2(machineId);
fs.writeFileSync(path.join(sb.STATE, "keys.json"), JSON.stringify({ machineId, key, name: "Default", createdAt: new Date().toISOString() }));
fs.writeFileSync(path.join(sb.STATE, "config", "settings.json"), JSON.stringify({ remoteEnabled: true, autoApprove: false, autoIntegrations: false }));
const head = headOf(key);

let cli = null;
let stopping = false;
const log = [];
async function stop(code = 0) {
  if (stopping) return;
  stopping = true;
  if (cli) { try { process.kill(-cli.pid, "SIGTERM"); } catch { /* gone */ } }
  await sleep(2500);
  // Remove the throw-away session from the backend (signed with this sandbox's own host key, read before the sandbox is deleted).
  let deleted = "skipped";
  try {
    const hk = JSON.parse(fs.readFileSync(path.join(sb.STATE, "config", "hostKey.json"), "utf8"));
    const field = (v) => { const s = v == null ? "" : String(v); return `${s.length}:${s}`; };
    const ts = Date.now();
    const payload = `9vibe-session-v1|${field(head)}${field(null)}${field(null)}${field(null)}${field(ts)}`;
    const sig = crypto.sign(null, Buffer.from(payload), crypto.createPrivateKey({ key: Buffer.from(hk.privateKey, "base64"), format: "der", type: "pkcs8" })).toString("base64");
    const r = await fetch(`${BACKEND}/api/session/delete`, { method: "DELETE", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ apiKey: head, ts, sig }), signal: AbortSignal.timeout(8000) });
    deleted = r.status;
  } catch (e) { deleted = `failed: ${e.message}`; }
  sb.cleanup();
  const changed = sb.verifyRealHome();
  const left = sb.leftovers();
  emit("stopped", { sessionDeleted: deleted, realHomeChanged: changed, sandboxRemoved: !left.dirExists, portFree: !left.portListening });
  process.exit(changed.length || left.dirExists || left.portListening ? 1 : code);
}
for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(sig, () => stop(0));
setTimeout(() => { emit("timeout", { minutes: MINUTES }); stop(0); }, MINUTES * 60_000).unref();

const env = {
  PATH: process.env.PATH, HOME: sb.HOME, USERPROFILE: sb.HOME, TMPDIR: sb.HOME, LANG: "en_US.UTF-8", SHELL: "/bin/sh", TERM: "xterm-256color", NO_COLOR: "1",
  VIBE9_ENV: "development",              // run host/index.js (there is no built dist/server.cjs in a source checkout)
  VIBE9_WORKER_URL: BACKEND, VIBE9_BIND_HOST: "127.0.0.1", VIBE9_AUTO_INTEGRATIONS: "0",
  ...(process.env.DEBUG ? { DEBUG: process.env.DEBUG } : {}),   // diagnosis only, e.g. DEBUG=engine*
};
const childLog = process.env.PHONETEST_CHILD_LOG ? fs.createWriteStream(process.env.PHONETEST_CHILD_LOG, { flags: "a" }) : null;
cli = spawn(process.execPath, [path.join(REPO, "host/cli/index.js"), "start"], { cwd: path.join(REPO, "host"), env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
const keep = (d) => { childLog?.write(d); log.push(String(d)); if (log.length > 400) log.splice(0, 200); };
cli.stdout.on("data", keep);
cli.stderr.on("data", keep);
cli.on("exit", (code, signal) => { if (!stopping) { emit("cli-exited", { code, signal, tail: log.join("").slice(-1200) }); stop(1); } });

// Wait until the CLI has a one-time code, which means: server up, session registered, relay attached.
let ui = null;
for (let i = 0; i < 120 && !stopping; i++) {
  try {
    const r = await local("/api/ui/state");
    if (r.ok) { ui = await r.json(); if (ui?.oneTimeKey && ui?.step === 5) break; }
  } catch { /* not up yet */ }
  await sleep(1000);
}
if (!ui?.oneTimeKey) { emit("not-ready", { step: ui?.step, tail: log.join("").slice(-1500) }); await stop(1); }
const connect = await fetch(`${BACKEND}/api/connect`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ apiKey: head }), signal: AbortSignal.timeout(8000) }).then(async (r) => ({ status: r.status, body: await r.json().catch(() => null) })).catch((e) => ({ status: 0, body: String(e) }));
emit("ready", { code: ui.oneTimeKey, expiresAt: ui.oneTimeKeyExpiresAt, head, backend: BACKEND, backendConnect: { status: connect.status, tunnelUrl: connect.body?.tunnelUrl ?? null, hasHostKeys: !!connect.body?.hostKeys } });

// Report devices as they appear. Approving is a separate, explicit step.
const seen = new Set();
const approvedSeen = new Set();
while (!stopping) {
  try {
    const pending = await (await local("/api/device/pending")).json();
    for (const p of pending.pending || []) if (!seen.has(p.socketId)) { seen.add(p.socketId); emit("pending", { socketId: p.socketId, deviceId: p.deviceId, ip: p.ip }); }
    const approved = await (await local("/api/device/approved")).json().catch(() => ({}));
    for (const a of approved.devices || approved.approved || []) { const id = a.deviceId || a.id; if (id && !approvedSeen.has(id)) { approvedSeen.add(id); emit("approved", { deviceId: id }); } }
  } catch { /* the host is restarting or stopping */ }
  await sleep(1500);
}
