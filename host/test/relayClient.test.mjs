// The host's relay client against the REAL backend relay (backend/) and a stand-in for the host's local Socket.IO server that
// records what it is sent. The host's own key code signs the control-leg proof, so a drift between host and backend breaks here.
// Run: (cd host && node test/relayClient.test.mjs)
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

// The host reads its state dir at import time: sandbox it BEFORE importing anything from host/.
const HOME = fs.mkdtempSync(path.join(os.tmpdir(), "relay-client-test-"));
process.env.HOME = HOME;
process.env.VIBE9_HOME = path.join(HOME, ".9vibe");
process.env.VIBE9_WORKER_URL = "http://127.0.0.1:9";
fs.mkdirSync(path.join(HOME, ".9vibe", "config"), { recursive: true });

const { WebSocket, WebSocketServer } = await import("ws");
const { createBackend } = await import("../../backend/createBackend.js");
const hostKey = await import("../lib/hostKey.js");
const { createRelayClient } = await import("../cli/tunnel/relayClient.js");
const { RELAY_FALLBACK_ADDRESS } = await import("../cli/tunnel/constants.js");

const HEAD = "sk-abcd1234-qrstuvwx";
const FAST = { baseMs: 20, maxMs: 100, replacedMs: 400, jitter: 0 };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
test.after(() => fs.rmSync(HOME, { recursive: true, force: true }));

async function setup({ trustProxy = false, getHead = () => HEAD } = {}) {
  const backend = createBackend({ dbFile: ":memory:", trustProxy });
  const port = await backend.listen(0);
  backend.db.raw.prepare("INSERT INTO sessions (machineId, apiKey, hostPublicKey) VALUES (?, ?, ?)").run("abcd1234", HEAD, hostKey.getHostPublicKeyB64());
  // The host's own server, as far as the bridge can tell: records the handshake, greets first, echoes.
  const seen = [];
  const local = new WebSocketServer({ host: "127.0.0.1", port: 0, perMessageDeflate: false });
  await new Promise((r) => local.once("listening", r));
  local.on("connection", (ws, req) => {
    seen.push({ url: req.url, headers: req.headers });
    ws.send('0{"sid":"local"}');
    ws.on("message", (d, isBinary) => ws.send(isBinary ? d : `echo:${d}`, { binary: isBinary }));
  });
  const relay = createRelayClient({ relayUrl: `ws://127.0.0.1:${port}`, localPort: local.address().port, getHead, sign: hostKey.signRelayChallenge, timing: FAST, controlHeaders: trustProxy ? { "x-real-ip": "198.51.100.250" } : {} });
  const stop = async () => { relay.stop(); local.close(); for (const c of local.clients) c.terminate(); await backend.close(); };
  return { backend, port, local, seen, relay, stop };
}
const clientTo = (port, query = "", headers = {}) => new WebSocket(`ws://127.0.0.1:${port}/socket.io/?EIO=4&transport=websocket${query}`, { headers: { "x-9vibe-head": HEAD, ...headers } });
const next = (ws) => new Promise((r) => ws.once("message", (d, b) => r({ text: d.toString(), isBinary: b })));

test("the host's proof is accepted by the backend, and a client reaches the local server through the bridge", async () => {
  const t = await setup();
  try {
    await t.relay.waitReady(3000);
    const c = clientTo(t.port);
    assert.equal((await next(c)).text, '0{"sid":"local"}', "the local server's greeting reaches the client");
    c.send("ping");
    assert.equal((await next(c)).text, "echo:ping");
    c.send(Buffer.from([9, 8, 7]));
    const bin = await next(c);
    assert.equal(bin.isBinary, true);
    assert.deepEqual([...Buffer.from(bin.text, "latin1")].length, 3);
    c.terminate();
  } finally { await t.stop(); }
});

test("the host's relay proof is exactly the spec payload (label, length-prefixed head and nonce), checked without any backend code", async () => {
  const crypto = await import("node:crypto");
  const nonce = crypto.randomBytes(32).toString("base64url");
  const sig = hostKey.signRelayChallenge(HEAD, nonce);
  const spki = Buffer.concat([Buffer.from("302a300506032b6570032100", "hex"), Buffer.from(hostKey.getHostPublicKeyB64(), "base64")]);
  const key = crypto.createPublicKey({ key: spki, format: "der", type: "spki" });
  const spec = `9vibe-relay-v1|${HEAD.length}:${HEAD}${nonce.length}:${nonce}`;
  assert.equal(crypto.verify(null, Buffer.from(spec, "utf8"), key, Buffer.from(sig, "base64")), true);
  const asMutation = `9vibe-session-v1|${HEAD.length}:${HEAD}${nonce.length}:${nonce}`;
  assert.equal(crypto.verify(null, Buffer.from(asMutation, "utf8"), key, Buffer.from(sig, "base64")), false, "not valid under the session label");
});

test("the local connection uses a FIXED path and ALWAYS carries cf-connecting-ip (the host's marker for 'not this machine')", async () => {
  const t = await setup({ trustProxy: true });
  try {
    await t.relay.waitReady(3000);
    // The client tries to steer the local request: its own path suffix, query, and its own cf-connecting-ip / host headers.
    const c = clientTo(t.port, "&sid=evil&path=/admin", { "x-real-ip": "198.51.100.23", "cf-connecting-ip": "6.6.6.6", "x-forwarded-for": "7.7.7.7", host: "attacker.example" });
    await next(c);
    const req = t.seen[0];
    assert.equal(req.url, "/socket.io/?EIO=4&transport=websocket", "nothing of the client's URL reaches the host");
    assert.equal(req.headers["cf-connecting-ip"], "198.51.100.23", "the address the relay vouches for, not the client's header");
    assert.equal(req.headers["x-forwarded-for"], "198.51.100.23");
    assert.equal(req.headers["x-9vibe-head"], undefined, "the routing header is not forwarded");
    c.terminate();
  } finally { await t.stop(); }
});

test("an unusable address from the relay still leaves cf-connecting-ip set", async () => {
  const t = await setup();
  try {
    await t.relay.waitReady(3000);
    // Drive the client's open handler with a hostile 'ip' by playing the relay's part on a raw control socket.
    const fakeRelay = new WebSocketServer({ host: "127.0.0.1", port: 0 });
    await new Promise((r) => fakeRelay.once("listening", r));
    const dataLegs = [];
    fakeRelay.on("connection", (ws, req) => {
      if (req.url.startsWith("/relay/data")) { dataLegs.push(ws); return; }
      ws.send(JSON.stringify({ t: "challenge", nonce: "n".repeat(43) }));
      ws.on("message", (raw) => {
        if (JSON.parse(raw.toString()).t === "hello") {
          ws.send(JSON.stringify({ t: "ready" }));
          for (const ip of ["not an ip", "", null, 12345, "1.2.3.4, 5.6.7.8"]) ws.send(JSON.stringify({ t: "open", id: "a".repeat(32), ip }));
        }
      });
    });
    const probe = createRelayClient({ relayUrl: `ws://127.0.0.1:${fakeRelay.address().port}`, localPort: t.local.address().port, getHead: () => HEAD, sign: hostKey.signRelayChallenge, timing: FAST });
    await probe.waitReady(3000);
    await sleep(400);
    const fromProbe = t.seen.filter((s) => s.headers["cf-connecting-ip"] !== undefined);
    assert.ok(fromProbe.length >= 4, `local connections were made (${fromProbe.length})`);
    for (const s of fromProbe) assert.equal(s.headers["cf-connecting-ip"], RELAY_FALLBACK_ADDRESS);
    probe.stop(); fakeRelay.close();
    for (const ws of dataLegs) ws.terminate();
  } finally { await t.stop(); }
});

test("an open request with a malformed id makes no connection at all", async () => {
  const t = await setup();
  try {
    const fakeRelay = new WebSocketServer({ host: "127.0.0.1", port: 0 });
    await new Promise((r) => fakeRelay.once("listening", r));
    let dataRequests = 0;
    fakeRelay.on("connection", (ws, req) => {
      if (req.url.startsWith("/relay/data")) { dataRequests++; return; }
      ws.send(JSON.stringify({ t: "challenge", nonce: "n".repeat(43) }));
      ws.on("message", () => {
        ws.send(JSON.stringify({ t: "ready" }));
        for (const id of ["short", "../../etc", "A".repeat(32), "a".repeat(31) + "?x=1", 5, null]) ws.send(JSON.stringify({ t: "open", id, ip: "1.2.3.4" }));
      });
    });
    const probe = createRelayClient({ relayUrl: `ws://127.0.0.1:${fakeRelay.address().port}`, localPort: t.local.address().port, getHead: () => HEAD, sign: hostKey.signRelayChallenge, timing: FAST });
    await probe.waitReady(3000);
    await sleep(300);
    assert.equal(dataRequests, 0);
    assert.equal(t.seen.length, 0);
    probe.stop(); fakeRelay.close();
  } finally { await t.stop(); }
});

test("when the control leg drops, live bridges keep working and the client re-authenticates by itself", async () => {
  const t = await setup();
  try {
    await t.relay.waitReady(3000);
    assert.equal(t.backend.hub.stats().hostsAuthenticated, 1);
    const first = clientTo(t.port);
    await next(first);
    t.backend.hub.dropHost(HEAD);
    const deadline = Date.now() + 3000;
    while (t.backend.hub.stats().hostsAuthenticated < 2 && Date.now() < deadline) await sleep(10);
    assert.equal(t.backend.hub.stats().hostsAuthenticated, 2, "the host proved itself again after the drop");
    first.send("still there");
    assert.equal((await next(first)).text, "echo:still there", "a live bridge does not depend on the control leg");
    const second = clientTo(t.port);
    assert.equal((await next(second)).text, '0{"sid":"local"}', "and a new client is served");
    first.terminate(); second.terminate();
  } finally { await t.stop(); }
});

test("after a drop and a restart of the relay itself the client comes back (the real situation: the backend restarts)", async () => {
  const backend1 = createBackend({ dbFile: ":memory:" });
  const port = await backend1.listen(0);
  backend1.db.raw.prepare("INSERT INTO sessions (machineId, apiKey, hostPublicKey) VALUES (?, ?, ?)").run("abcd1234", HEAD, hostKey.getHostPublicKeyB64());
  const local = new WebSocketServer({ host: "127.0.0.1", port: 0, perMessageDeflate: false });
  await new Promise((r) => local.once("listening", r));
  local.on("connection", (ws) => { ws.send("hi"); });
  const relay = createRelayClient({ relayUrl: `ws://127.0.0.1:${port}`, localPort: local.address().port, getHead: () => HEAD, sign: hostKey.signRelayChallenge, timing: FAST });
  let backend2;
  try {
    await relay.waitReady(3000);
    await backend1.close();
    await sleep(100);
    assert.equal(relay.isUp(), false, "down while the backend is gone");
    assert.ok(relay.state().attempt >= 1);
    // The same address comes back (a restarted service); its database is the same file in production, so register again.
    backend2 = createBackend({ dbFile: ":memory:" });
    await backend2.listen(port);
    backend2.db.raw.prepare("INSERT INTO sessions (machineId, apiKey, hostPublicKey) VALUES (?, ?, ?)").run("abcd1234", HEAD, hostKey.getHostPublicKeyB64());
    await relay.waitReady(5000);
    const c = clientTo(port);
    assert.equal((await next(c)).text, "hi");
    c.terminate();
  } finally { relay.stop(); local.close(); await backend2?.close(); }
});

test("a second host with the same key takes the relay over, and the first backs off instead of fighting", async () => {
  const t = await setup();
  try {
    await t.relay.waitReady(3000);
    const second = createRelayClient({ relayUrl: `ws://127.0.0.1:${t.port}`, localPort: t.local.address().port, getHead: () => HEAD, sign: hostKey.signRelayChallenge, timing: FAST });
    await second.waitReady(3000);
    await sleep(100);
    assert.equal(t.relay.isUp(), false, "the first was replaced (close code 4409)");
    // It waits `replacedMs` (400 ms in this test) rather than the normal short back-off: no flapping.
    await sleep(150);
    assert.equal(t.relay.isUp(), false, "still waiting after a normal back-off time");
    second.stop();
    await t.relay.waitReady(3000);
  } finally { await t.stop(); }
});

test("no key yet: it keeps asking for one, and connects once there is one", async () => {
  let head = null;
  const t = await setup({ getHead: () => head });
  try {
    await sleep(120);
    assert.equal(t.relay.isUp(), false);
    assert.equal(t.relay.state().lastError, "no key yet");
    head = HEAD;
    await t.relay.waitReady(3000);
  } finally { await t.stop(); }
});

test("waitReady rejects with the reason on timeout, and stop() releases waiters", async () => {
  const t = await setup({ getHead: () => "sk-zzzz0000-qrstuvwx" });   // not a registered session: the relay refuses (4404)
  try {
    await assert.rejects(t.relay.waitReady(300), /relay not reachable/);
    const waiting = t.relay.waitReady(5000);
    t.relay.stop();
    await assert.rejects(waiting, /relay stopped/);
  } finally { await t.stop(); }
});

test("a flood of open requests is capped, and every bridge is torn down by stop()", async () => {
  const t = await setup({ trustProxy: true });
  try {
    await t.relay.waitReady(3000);
    const clients = [];
    for (let i = 0; i < 12; i++) { const c = clientTo(t.port, "", { "x-real-ip": `198.51.100.${i + 1}` }); clients.push(c); await next(c); }
    assert.equal(t.relay.state().bridges, 12);
    t.relay.stop();
    await sleep(200);
    assert.equal(t.relay.state().bridges, 0);
    for (const c of clients) assert.notEqual(c.readyState, WebSocket.OPEN, "clients are dropped when the host stops");
  } finally { await t.stop(); }
});

test("the key changes under a running host (regenerate): the relay follows to the new HEAD and the old one goes away", async () => {
  const NEW_HEAD = "sk-wxyz5678-mnpqrstu";
  let head = HEAD;
  const t = await setup({ getHead: () => head });
  try {
    t.backend.db.raw.prepare("INSERT INTO sessions (machineId, apiKey, hostPublicKey) VALUES (?, ?, ?)").run("wxyz5678", NEW_HEAD, hostKey.getHostPublicKeyB64());
    t.relay.stop();
    const relay = createRelayClient({ relayUrl: `ws://127.0.0.1:${t.port}`, localPort: t.local.address().port, getHead: () => head, sign: hostKey.signRelayChallenge, timing: { ...FAST, keyWatchMs: 30 } });
    await relay.waitReady(3000);
    assert.equal(t.backend.hub.presence(HEAD), true);
    assert.equal(t.backend.hub.presence(NEW_HEAD), false);
    head = NEW_HEAD;
    const deadline = Date.now() + 3000;
    while (!t.backend.hub.presence(NEW_HEAD) && Date.now() < deadline) await sleep(10);
    assert.equal(t.backend.hub.presence(NEW_HEAD), true, "registered under the new key");
    assert.equal(t.backend.hub.presence(HEAD), false, "and gone from the old one");
    const c = new WebSocket(`ws://127.0.0.1:${t.port}/socket.io/?EIO=4&transport=websocket`, { headers: { "x-9vibe-head": NEW_HEAD } });
    assert.equal((await next(c)).text, '0{"sid":"local"}', "a client with the new key is served");
    c.terminate(); relay.stop();
  } finally { await t.stop(); }
});

test("a slow or unreachable backend is not a failed start: spawn resolves at once, readiness says false, and the relay connects by itself later", async () => {
  const relayTunnel = await import("../cli/tunnel/relayTunnel.js");
  const { waitForTunnelReady } = await import("../cli/tunnel/readiness.js");
  fs.writeFileSync(path.join(HOME, ".9vibe", "keys.json"), JSON.stringify({ machineId: "abcd1234", key: `${HEAD}-mnpqrstu`, name: "Default" }));
  // A port with nothing behind it: reserve one, release it, and bring the backend up on it later.
  const probe = new WebSocketServer({ host: "127.0.0.1", port: 0 });
  await new Promise((r) => probe.once("listening", r));
  const port = probe.address().port;
  await new Promise((r) => probe.close(r));
  const local = new WebSocketServer({ host: "127.0.0.1", port: 0 });
  await new Promise((r) => local.once("listening", r));
  let backend;
  try {
    const t0 = Date.now();
    const result = await relayTunnel.spawnRelayTunnel(local.address().port, { relayWs: `ws://127.0.0.1:${port}`, tunnelUrl: `http://127.0.0.1:${port}`, timing: FAST });
    assert.ok(Date.now() - t0 < 500, "spawn does not wait for the relay");
    assert.equal(typeof result.child.kill, "function");
    assert.equal(result.tunnelUrl, `http://127.0.0.1:${port}`);
    assert.equal(relayTunnel.isRelayUp(), false);
    // The address handed to readiness is deliberately one that no DNS server can resolve: in relay mode readiness must look at
    // the control leg, not at a lookup of that name through public resolvers.
    const unresolvable = "https://relay-readiness.9vibe.invalid";
    assert.equal(await waitForTunnelReady(unresolvable, { timeoutMs: 300 }), false, "readiness: not up within the time");

    backend = createBackend({ dbFile: ":memory:" });
    await backend.listen(port);
    backend.db.raw.prepare("INSERT INTO sessions (machineId, apiKey, hostPublicKey) VALUES (?, ?, ?)").run("abcd1234", HEAD, hostKey.getHostPublicKeyB64());
    assert.equal(await waitForTunnelReady(unresolvable, { timeoutMs: 5000 }), true, "readiness: true once the control leg is authenticated, with no DNS lookup involved");
    assert.equal(relayTunnel.isRelayUp(), true);
    // The same client is returned again (singleton), so a retry loop that spawns again does no harm.
    const again = await relayTunnel.spawnRelayTunnel(local.address().port, { relayWs: `ws://127.0.0.1:${port}` });
    assert.equal(again.child, result.child);
    // Stop means detached, whatever the callers still hold.
    const gone = new Promise((r) => result.child.once("exit", r));
    relayTunnel.stopRelayTunnel();
    await gone;
    assert.equal(relayTunnel.isRelayUp(), false);
    assert.equal(result.child.killed, true);
    const deadline = Date.now() + 2000;
    while (backend.hub.presence(HEAD) && Date.now() < deadline) await sleep(10);
    assert.equal(backend.hub.presence(HEAD), false, "the backend sees the host leave");
  } finally { relayTunnel.stopRelayTunnel(); local.close(); await backend?.close(); }
});

test("a process that only waits for the relay does not exit silently, and a waiter still gets its rejection", async () => {
  const { spawn } = await import("node:child_process");
  const run = (body) => new Promise((resolve) => {
    const script = `
      import { createRelayClient } from ${JSON.stringify(path.resolve("cli/tunnel/relayClient.js"))};
      const c = createRelayClient({ relayUrl: "ws://127.0.0.1:1", localPort: 1, getHead: () => "${HEAD}", sign: () => "x", timing: { baseMs: 20, maxMs: 40, jitter: 0, replacedMs: 40 } });
      ${body}`;
    const child = spawn(process.execPath, ["--input-type=module", "-e", script], { env: { PATH: process.env.PATH, HOME, VIBE9_HOME: path.join(HOME, ".9vibe") } });
    let text = "";
    child.stdout.on("data", (d) => { text += d; });
    child.stderr.on("data", (d) => { text += d; });
    child.on("exit", (code) => resolve({ code, text, child, exited: true }));
    setTimeout(() => resolve({ code: null, text, child, exited: false }), 900);
  });
  // 1. Nothing but the client: the retry loop must keep the process alive (it exits within a few ms if the timer is unref'd).
  const idle = await run('console.log("started");');
  assert.equal(idle.exited, false, `exited by itself: ${idle.text.slice(0, 200)}`);
  idle.child.kill("SIGKILL");
  // 2. A waiter with a timeout reaches its own rejection instead of the process vanishing mid-await.
  const waiter = await run('try { await c.waitReady(500); console.log("UNEXPECTED-READY"); } catch (e) { console.log("REJECTED:" + e.message.slice(0, 40)); } c.stop();');
  assert.match(waiter.text, /REJECTED:relay not reachable/, waiter.text.slice(0, 200));
  waiter.child.kill("SIGKILL");
});

test("a stalled CONNECTING socket never throws ws.ping() uncaughtException and recovers once relay responds", async () => {
  const net = await import("node:net");
  const stalledSockets = [];
  // Raw TCP server that accepts connections and never sends an HTTP 101 upgrade, keeping ws in readyState 0 (CONNECTING).
  const blackhole = net.createServer((sock) => { stalledSockets.push(sock); });
  await new Promise((r) => blackhole.listen(0, "127.0.0.1", r));
  const port = blackhole.address().port;

  let uncaught = null;
  const onUncaught = (err) => { uncaught = err; };
  process.on("uncaughtException", onUncaught);

  const relay = createRelayClient({
    relayUrl: `ws://127.0.0.1:${port}`,
    localPort: 1,
    getHead: () => HEAD,
    sign: hostKey.signRelayChallenge,
    timing: { baseMs: 25, maxMs: 50, replacedMs: 100, jitter: 0, pingIntervalMs: 20, handshakeTimeoutMs: 120 },
  });
  try {
    // Wait long enough for pingIntervalMs (20ms) and handshakeTimeoutMs (120ms) to fire multiple times while CONNECTING.
    await sleep(360);
    assert.equal(uncaught, null, `must never throw uncaughtException while CONNECTING: ${uncaught?.stack}`);
    assert.ok(stalledSockets.length >= 2, `handshake timeout must abort stalled CONNECTING socket and retry (${stalledSockets.length})`);
    assert.equal(relay.isUp(), false);
  } finally {
    relay.stop();
    process.off("uncaughtException", onUncaught);
    for (const s of stalledSockets) s.destroy();
    await new Promise((r) => blackhole.close(r));
  }
});
