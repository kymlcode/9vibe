// The relay hub over real sockets: a fake host (control + data legs), fake clients, no code from host/ (it runs on the server).
// Run: node backend/test/relay.test.mjs
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { test } from "node:test";
import { WebSocket } from "ws";
import { createBackend } from "../createBackend.js";
import { cacheKeys, invalidateCache } from "../../web/shared/utils/db.js";

const HEAD_A = "sk-abcd1234-qrstuvwx";
const HEAD_B = "sk-wxyz5678-mnpqrstu";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function newIdentity() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
  return { privateKey, pub: publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64") };
}
// Written out by hand, not imported from the relay: if the label or the framing drifts in the hub, this test goes red.
const proof = (id, head, nonce) => crypto.sign(null, Buffer.from(`9vibe-relay-v1|${head.length}:${head}${nonce.length}:${nonce}`), id.privateKey).toString("base64");

async function startRelay({ trustProxy = false, overrides = {} } = {}) {
  const backend = createBackend({ dbFile: ":memory:", trustProxy, relayOverrides: overrides });
  const port = await backend.listen(0);
  const register = (head, identity, { keyless = false } = {}) => backend.db.raw
    .prepare("INSERT OR REPLACE INTO sessions (machineId, apiKey, hostPublicKey) VALUES (?, ?, ?)").run(head.split("-")[1], head, keyless ? null : identity.pub);
  return { backend, port, base: `ws://127.0.0.1:${port}`, register, trustProxy };
}

const opened = (ws) => new Promise((resolve, reject) => { ws.once("open", resolve); ws.once("error", reject); ws.once("unexpected-response", (_q, res) => reject(Object.assign(new Error(`HTTP ${res.statusCode}`), { status: res.statusCode }))); });
const closed = (ws) => new Promise((resolve) => ws.once("close", (code, reason) => resolve({ code, reason: reason.toString() })));
const nextMessage = (ws) => new Promise((resolve) => ws.once("message", (data, isBinary) => resolve({ data, isBinary })));
// The next frame that matches (a host sends its greeting first; the test waits for the one it is about).
const waitFor = (ws, match) => new Promise((resolve) => { const on = (d, b) => { if (match(d.toString())) { ws.off("message", on); resolve({ data: d, isBinary: b }); } }; ws.on("message", on); });
const statusOf = (ws) => new Promise((resolve) => { ws.once("unexpected-response", (_q, res) => resolve(res.statusCode)); ws.once("open", () => resolve(101)); ws.once("error", () => resolve(0)); });

// A host: authenticates its control leg and answers each "open" by dialling a data leg, which then behaves like the local
// Socket.IO server (sends a greeting first, then echoes with a prefix).
async function startHost(relay, head, identity, { answer = true, wrongSig = false, onData } = {}) {
  // Behind the proxy every request carries x-real-ip (Caddy sets it), the host's control leg included.
  const control = new WebSocket(`${relay.base}/relay/host`, { headers: relay.trustProxy ? { "x-real-ip": "198.51.100.250" } : {} });
  const opens = [];
  const legs = [];
  const ready = new Promise((resolve, reject) => {
    control.on("message", (raw) => {
      const msg = JSON.parse(raw.toString());
      if (msg.t === "challenge") {
        const sig = wrongSig ? proof(newIdentity(), head, msg.nonce) : proof(identity, head, msg.nonce);
        control.send(JSON.stringify({ t: "hello", head, sig }));
      } else if (msg.t === "ready") resolve(true);
      else if (msg.t === "open") {
        opens.push(msg);
        if (answer) legs.push(openLeg(msg.id));
      }
    });
    control.once("close", (code, reason) => reject(Object.assign(new Error(`control closed ${code}`), { code, reason: reason.toString() })));
    control.once("error", reject);
  });
  function openLeg(id) {
    const leg = new WebSocket(`${relay.base}/relay/data?id=${id}`);
    leg.on("open", () => leg.send(`0{"sid":"${id.slice(0, 6)}"}`));
    leg.on("message", (data, isBinary) => {
      if (onData) return onData(leg, data, isBinary);
      leg.send(isBinary ? data : `echo:${data}`, { binary: isBinary });
    });
    leg.on("error", () => {});
    return leg;
  }
  await ready;
  return { control, opens, legs, openLeg, stop: () => { control.terminate(); legs.forEach((l) => l.terminate()); } };
}

const connectClient = (relay, head, extra = {}) => new WebSocket(`${relay.base}/socket.io/?EIO=4&transport=websocket`, { headers: { "x-9vibe-head": head, ...extra } });

test("frames cross both ways with their type and order intact, including a large binary frame", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  const client = connectClient(relay, HEAD_A);
  try {
    const greeting = await nextMessage(client);
    assert.equal(greeting.isBinary, false, "the greeting the host sent first is a text frame");
    assert.match(greeting.data.toString(), /^0\{"sid"/);
    const got = [];
    client.on("message", (d, b) => got.push([b, d.toString()]));
    for (let i = 0; i < 200; i++) client.send(`m${i}`);
    client.send(Buffer.from([1, 2, 3, 255]));
    const big = crypto.randomBytes(5 * 1024 * 1024);
    client.send(big);
    while (got.length < 202) await sleep(10);
    assert.deepEqual(got.slice(0, 200).map(([b, t]) => [b, t]), Array.from({ length: 200 }, (_, i) => [false, `echo:m${i}`]), "200 text frames in order");
    assert.equal(got[200][0], true, "binary stays binary");
    assert.equal(got[200][0], true, "the 4-byte binary frame");
    assert.equal(got[201][0], true, "the 5 MB binary frame");
  } finally { client.terminate(); host.stop(); await relay.backend.close(); }
});

test("a 5 MB binary frame arrives byte for byte", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  const client = connectClient(relay, HEAD_A);
  try {
    await nextMessage(client);
    const big = crypto.randomBytes(5 * 1024 * 1024);
    client.send(big);
    const echoed = await nextMessage(client);
    assert.equal(echoed.isBinary, true);
    assert.ok(crypto.timingSafeEqual(echoed.data, big));
  } finally { client.terminate(); host.stop(); await relay.backend.close(); }
});

test("a close on either side reaches the other with the same code", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  try {
    const c1 = connectClient(relay, HEAD_A);
    await nextMessage(c1);
    const leg1 = host.legs[0];
    const legClosed = closed(leg1);
    c1.close(4001, "bye");
    assert.equal((await legClosed).code, 4001);

    const c2 = connectClient(relay, HEAD_A);
    await nextMessage(c2);
    const clientClosed = closed(c2);
    host.legs[1].close(4002, "host done");
    assert.equal((await clientClosed).code, 4002);
  } finally { host.stop(); await relay.backend.close(); }
});

test("routing: no host is 503, a bad or tail-bearing HEAD is 400, and the query form works", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  try {
    assert.equal(await statusOf(connectClient(relay, HEAD_A)), 503, "no host attached");
    assert.equal(await statusOf(new WebSocket(`${relay.base}/socket.io/?EIO=4&transport=websocket`)), 400, "no head");
    assert.equal(await statusOf(connectClient(relay, "sk-abcd1234-qrstuvwx-mnpqrstu")), 400, "a key that carries a TAIL is refused, never routed");
    assert.equal(await statusOf(connectClient(relay, "garbage")), 400);
    const host = await startHost(relay, HEAD_A, id);
    const viaQuery = new WebSocket(`${relay.base}/socket.io/?EIO=4&transport=websocket&h=${HEAD_A}`);
    assert.match((await nextMessage(viaQuery)).data.toString(), /^0\{/);
    viaQuery.terminate(); host.stop();
    assert.equal(await statusOf(new WebSocket(`${relay.base}/nope`)), 404);
  } finally { await relay.backend.close(); }
});

test("the control leg: a wrong signature, an unknown HEAD and a row with no host key are all refused", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  relay.register(HEAD_B, id, { keyless: true });
  try {
    await assert.rejects(startHost(relay, HEAD_A, id, { wrongSig: true }), { code: 4401 });
    await assert.rejects(startHost(relay, "sk-zzzz0000-qrstuvwx", id), { code: 4404 });
    await assert.rejects(startHost(relay, HEAD_B, id), { code: 4404 });
    const ok = await startHost(relay, HEAD_A, id);
    assert.equal(relay.backend.hub.presence(HEAD_A), true);
    ok.stop();
  } finally { await relay.backend.close(); }
});

test("a signature made for one challenge does not work on the next connection (no replay), nor under the session label", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  try {
    const first = new WebSocket(`${relay.base}/relay/host`);
    const challenge1 = await new Promise((r) => first.once("message", (m) => r(JSON.parse(m.toString()))));
    const captured = proof(id, HEAD_A, challenge1.nonce);
    first.terminate();
    const second = new WebSocket(`${relay.base}/relay/host`);
    await new Promise((r) => second.once("message", r));
    second.send(JSON.stringify({ t: "hello", head: HEAD_A, sig: captured }));
    assert.equal((await closed(second)).code, 4401, "a replayed proof is refused");

    // The same key signing under the session-mutation label must not be accepted as a relay proof.
    const third = new WebSocket(`${relay.base}/relay/host`);
    const c3 = await new Promise((r) => third.once("message", (m) => r(JSON.parse(m.toString()))));
    const wrongLabel = crypto.sign(null, Buffer.from(`9vibe-session-v1|${HEAD_A.length}:${HEAD_A}${c3.nonce.length}:${c3.nonce}`), id.privateKey).toString("base64");
    third.send(JSON.stringify({ t: "hello", head: HEAD_A, sig: wrongLabel }));
    assert.equal((await closed(third)).code, 4401);
    assert.equal(relay.backend.hub.presence(HEAD_A), false);
  } finally { await relay.backend.close(); }
});

test("a newer authenticated control leg replaces the old one, and the old one's waiting clients are dropped", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const first = await startHost(relay, HEAD_A, id, { answer: false });
  try {
    const waiting = connectClient(relay, HEAD_A);
    await opened(waiting);
    const waitingClosed = closed(waiting);
    const firstClosed = closed(first.control);
    const second = await startHost(relay, HEAD_A, id);
    assert.equal((await firstClosed).code, 4409);
    assert.equal((await waitingClosed).code, 1013, "a client that was waiting on the old host is told to retry");
    const fresh = connectClient(relay, HEAD_A);
    assert.match((await nextMessage(fresh)).data.toString(), /^0\{/, "the new host serves new clients");
    fresh.terminate(); second.stop();
  } finally { first.stop(); await relay.backend.close(); }
});

test("data legs: unknown, malformed and reused ids are refused, and one host's data never reaches another HEAD's client", async () => {
  const relay = await startRelay();
  const idA = newIdentity(), idB = newIdentity();
  relay.register(HEAD_A, idA);
  relay.register(HEAD_B, idB);
  const hostA = await startHost(relay, HEAD_A, idA, { answer: false, onData: (leg, data) => leg.send(`A-saw:${data}`) });
  const hostB = await startHost(relay, HEAD_B, idB, { answer: false, onData: (leg, data) => leg.send(`B-saw:${data}`) });
  try {
    assert.equal(await statusOf(new WebSocket(`${relay.base}/relay/data?id=${"0".repeat(32)}`)), 404);
    assert.equal(await statusOf(new WebSocket(`${relay.base}/relay/data?id=nope`)), 404);
    const cA = connectClient(relay, HEAD_A);
    await opened(cA);
    const cB = connectClient(relay, HEAD_B);
    await opened(cB);
    while (hostA.opens.length < 1 || hostB.opens.length < 1) await sleep(5);
    assert.equal(await statusOf(new WebSocket(`${relay.base}/relay/data?id=${hostA.opens[0].id}`)), 101, "the id works once");
    assert.equal(await statusOf(new WebSocket(`${relay.base}/relay/data?id=${hostA.opens[0].id}`)), 404, "and only once");
    const dataB = hostB.openLeg(hostB.opens[0].id);
    await opened(dataB);
    cB.send("hello-from-B-client");
    assert.equal((await waitFor(cB, (t) => t.startsWith("B-saw:"))).data.toString(), "B-saw:hello-from-B-client");
    cA.terminate(); cB.terminate();
  } finally { hostA.stop(); hostB.stop(); await relay.backend.close(); }
});

test("a host that never dials back: the waiting client is closed after the pair timeout", async () => {
  const relay = await startRelay({ overrides: { pairMs: 300 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id, { answer: false });
  try {
    const c = connectClient(relay, HEAD_A);
    await opened(c);
    const t0 = Date.now();
    const { code } = await closed(c);
    assert.equal(code, 1013);
    assert.ok(Date.now() - t0 < 2000);
    assert.equal(relay.backend.hub.stats().pairTimeouts, 1);
    const settle = Date.now() + 2000;
    while (relay.backend.hub.stats().pending !== 0 && Date.now() < settle) await sleep(10);
    assert.equal(relay.backend.hub.stats().pending, 0, "nothing is left waiting");
  } finally { host.stop(); await relay.backend.close(); }
});

test("caps: waiting opens per HEAD, live legs per address, and new connections per minute per address", async () => {
  const relay = await startRelay({ trustProxy: true });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const asClient = (ip) => connectClient(relay, HEAD_A, { "x-real-ip": ip });
  try {
    // 8 waiting opens per HEAD (the host never answers); the ninth is refused. Spread over addresses so only the HEAD cap applies.
    const silent = await startHost(relay, HEAD_A, id, { answer: false });
    const waiting = [];
    for (let i = 0; i < 8; i++) { const c = asClient(`198.51.100.${i + 1}`); await opened(c); waiting.push(c); }
    assert.equal(await statusOf(asClient("198.51.100.99")), 503, "ninth waiting open on one HEAD");
    waiting.forEach((c) => c.terminate()); silent.stop();
    await sleep(100);

    // 8 live legs from one address; the ninth is 429. A different address is unaffected.
    const host = await startHost(relay, HEAD_A, id);
    const live = [];
    for (let i = 0; i < 8; i++) { const c = asClient("203.0.113.5"); await nextMessage(c); live.push(c); }
    assert.equal(await statusOf(asClient("203.0.113.5")), 429, "ninth live leg from one address");
    const other = asClient("203.0.113.6");
    await nextMessage(other);
    live.push(other);
    live.forEach((c) => c.terminate()); host.stop();
    await sleep(100);

    // 30 new connections a minute per address (counted even when they are refused for another reason).
    let last = 0;
    for (let i = 0; i < 40; i++) last = await statusOf(asClient("192.0.2.77"));
    assert.equal(last, 429);
  } finally { await relay.backend.close(); }
});

test("per-HEAD cap on live legs is 16, whatever the addresses", async () => {
  const relay = await startRelay({ trustProxy: true });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  const live = [];
  try {
    for (let i = 0; i < 16; i++) { const c = connectClient(relay, HEAD_A, { "x-real-ip": `198.51.100.${i + 1}` }); await nextMessage(c); live.push(c); }
    assert.equal(await statusOf(connectClient(relay, HEAD_A, { "x-real-ip": "198.51.100.200" })), 503);
    live[0].terminate();
    await sleep(150);
    const again = connectClient(relay, HEAD_A, { "x-real-ip": "198.51.100.201" });
    await nextMessage(again);
    live.push(again);
  } finally { live.forEach((c) => c.terminate()); host.stop(); await relay.backend.close(); }
});

test("the open message carries the client's address (from the proxy header), and an untrusted header is not believed", async () => {
  const relay = await startRelay({ trustProxy: true });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  try {
    const c = connectClient(relay, HEAD_A, { "x-real-ip": "198.51.100.42", "cf-connecting-ip": "6.6.6.6" });
    await nextMessage(c);
    assert.equal(host.opens[0].ip, "198.51.100.42");
    c.terminate();
  } finally { host.stop(); await relay.backend.close(); }
});

test("a frame over the size limit closes the connection with 1009", async () => {
  const relay = await startRelay({ overrides: { maxPayload: 1024 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  try {
    const c = connectClient(relay, HEAD_A);
    await nextMessage(c);
    const gone = closed(c);
    c.send(Buffer.alloc(4096));
    assert.equal((await gone).code, 1009);
  } finally { host.stop(); await relay.backend.close(); }
});

test("back-pressure: a host that stops reading makes the relay pause the client, and nothing is lost when it resumes", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  let received = 0;
  const host = await startHost(relay, HEAD_A, id, { onData: (leg, data) => { received += data.length; } });
  try {
    const c = connectClient(relay, HEAD_A);
    await nextMessage(c);
    const leg = host.legs[0];
    leg.pause();                                   // the host side stops reading: TCP backs up behind it
    const chunk = crypto.randomBytes(1024 * 1024);   // incompressible: the legs deflate, so a constant fill would never back up
    const total = 160;                             // 160 MB offered
    for (let i = 0; i < total; i++) { c.send(chunk); if (c.bufferedAmount > 8 * chunk.length) await sleep(5); }
    const deadline = Date.now() + 5000;
    while (relay.backend.hub.stats().pauses === 0 && Date.now() < deadline) await sleep(20);
    assert.ok(relay.backend.hub.stats().pauses > 0, "the relay paused the sender instead of buffering without limit");
    leg.resume();
    const end = Date.now() + 30_000;
    while (received < total * chunk.length && Date.now() < end) await sleep(50);
    assert.equal(received, total * chunk.length, "every byte arrived");
  } finally { host.stop(); await relay.backend.close(); }
});

test("/api/connect: a host that stopped beating is offline unless its control leg is attached; without an address it is 200 with a null one", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const http = `http://127.0.0.1:${relay.port}`;
  const connect = async () => { const r = await fetch(`${http}/api/connect`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ apiKey: HEAD_A }) }); return { status: r.status, json: await r.json() }; };
  const sql = (q, ...p) => relay.backend.db.raw.prepare(q).run(...p);
  try {
    const noAddress = await connect();
    assert.equal(noAddress.status, 200, "the real route: registered, no address yet");
    assert.equal(noAddress.json.tunnelUrl, null);

    sql("UPDATE sessions SET tunnelUrl = 'https://9vibe.cc', agentSeenAt = datetime('now', '-10 minutes') WHERE apiKey = ?", HEAD_A);
    invalidateCache(cacheKeys.tunnel(HEAD_A));           // connect caches a resolved address for 10 s, as on the Worker
    const stale = await connect();
    assert.deepEqual([stale.status, stale.json.error], [503, "agent-offline"], "no heartbeat for 10 minutes and nothing on the relay");

    const host = await startHost(relay, HEAD_A, id);
    const rescued = await connect();
    assert.equal(rescued.status, 200, "a stale heartbeat is rescued by a live control leg (the room probe answers)");
    assert.equal(rescued.json.tunnelUrl, "https://9vibe.cc");
    host.stop();
    await sleep(100);
    assert.equal((await connect()).status, 503, "and it goes away with the control leg");
  } finally { await relay.backend.close(); }
});

test("a plain HTTP request to the relay paths does not crash anything, and shutdown ends open legs at once", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  const c = connectClient(relay, HEAD_A);
  await nextMessage(c);
  assert.equal((await fetch(`http://127.0.0.1:${relay.port}/relay/host`)).status, 404);
  assert.equal((await fetch(`http://127.0.0.1:${relay.port}/relay/data?id=${"a".repeat(32)}`)).status, 404);
  const gone = closed(c);
  const t0 = Date.now();
  await relay.backend.close();
  await gone;
  assert.ok(Date.now() - t0 < 2000, "legs are terminated on shutdown, not left to time out");
  host.stop();
});

test("shutdown also ends a client leg that is still waiting for its host", async () => {
  const relay = await startRelay({ overrides: { pairMs: 30_000 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id, { answer: false });
  const c = connectClient(relay, HEAD_A);
  await opened(c);
  const gone = closed(c);
  const t0 = Date.now();
  await relay.backend.close();
  await gone;
  assert.ok(Date.now() - t0 < 2000, "a waiting client is terminated on shutdown, not left until its pair timer");
  host.stop();
});

test("waiting client legs are not read, and they count against the per-address and the total caps (review finding: 16 waiting legs held 263 MB)", async () => {
  const relay = await startRelay({ trustProxy: true, overrides: { pairMs: 5000, maxClientsTotal: 5 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id, { answer: false });
  const waiting = [];
  try {
    // From ONE address: 8 waiting legs fill its allowance (they are not paired yet); the ninth is refused.
    for (let i = 0; i < 5; i++) { const c = connectClient(relay, HEAD_A, { "x-real-ip": "203.0.113.10" }); await opened(c); waiting.push(c); }
    assert.equal(relay.backend.hub.stats().clients, 5);
    assert.equal(await statusOf(connectClient(relay, HEAD_A, { "x-real-ip": "203.0.113.11" })), 503, "the total cap (5 here) applies across addresses");
    waiting.forEach((c) => c.terminate());
    await sleep(100);
    assert.equal(relay.backend.hub.stats().clients, 0, "closing releases the count");
  } finally { waiting.forEach((c) => c.terminate()); host.stop(); await relay.backend.close(); }

  const relay2 = await startRelay({ trustProxy: true, overrides: { pairMs: 5000 } });
  relay2.register(HEAD_A, id);
  const host2 = await startHost(relay2, HEAD_A, id, { answer: false });
  const more = [];
  try {
    for (let i = 0; i < 8; i++) { const c = connectClient(relay2, HEAD_A, { "x-real-ip": "203.0.113.20" }); await opened(c); more.push(c); }
    assert.equal(await statusOf(connectClient(relay2, HEAD_A, { "x-real-ip": "203.0.113.20" })), 429, "a ninth WAITING leg from one address is refused");
  } finally { more.forEach((c) => c.terminate()); host2.stop(); await relay2.backend.close(); }
});

test("a waiting client is not read: what it sends meanwhile (frames, and a big frame sent together with the upgrade) is held and delivered intact after pairing", async () => {
  const net = await import("node:net");
  const relay = await startRelay({ overrides: { pairMs: 10_000 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const seen = [];
  const host = await startHost(relay, HEAD_A, id, { answer: false, onData: (leg, data, isBinary) => seen.push([isBinary, data.length, data.toString().slice(0, 12)]) });
  try {
    // 1. Forty small frames while the host has not answered. Were they read, a bounded queue would drop the connection.
    const c = connectClient(relay, HEAD_A);
    await opened(c);
    for (let i = 0; i < 40; i++) c.send(`early-${i}`);
    await sleep(150);
    assert.equal(c.readyState, WebSocket.OPEN, "still connected while waiting");
    while (host.opens.length < 1) await sleep(5);
    host.openLeg(host.opens[0].id);
    const deadline = Date.now() + 3000;
    while (seen.length < 40 && Date.now() < deadline) await sleep(10);
    assert.deepEqual(seen.slice(0, 40).map((x) => x[2]), Array.from({ length: 40 }, (_, i) => `early-${i}`), "all 40 arrive, in order");
    c.terminate();
    seen.length = 0;

    // 2. A 300 KB frame written in the same TCP chunk as the upgrade request: it arrives as the handshake's `head`.
    const key = crypto.randomBytes(16).toString("base64");
    const mask = crypto.randomBytes(4);
    const body = Buffer.alloc(300_000, 0x61);
    const masked = Buffer.from(body.map((b, i) => b ^ mask[i % 4]));
    const hdr = Buffer.from([0x81, 0xff, 0, 0, 0, 0, (body.length >> 24) & 255, (body.length >> 16) & 255, (body.length >> 8) & 255, body.length & 255]);
    const raw = net.connect(relay.port, "127.0.0.1");
    raw.on("error", () => {});
    let closedEarly = false;
    raw.on("close", () => { closedEarly = true; });
    raw.write(Buffer.concat([Buffer.from(`GET /socket.io/?EIO=4&transport=websocket HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ${key}\r\nx-9vibe-head: ${HEAD_A}\r\n\r\n`), hdr, mask, masked]));
    while (host.opens.length < 2) await sleep(5);
    await sleep(200);
    assert.equal(closedEarly, false, "not dropped for what it sent while waiting");
    host.openLeg(host.opens[1].id);
    const end = Date.now() + 3000;
    while (!seen.some((x) => x[1] === 300_000) && Date.now() < end) await sleep(10);
    assert.ok(seen.some((x) => x[1] === 300_000 && x[2] === "aaaaaaaaaaaa"), "the whole 300 KB frame arrives intact after pairing");
    raw.destroy();
  } finally { host.stop(); await relay.backend.close(); }
});

// Starscream 4.0.8 (the iOS app's WebSocket library) marks its PONG frame as compressed once permessage-deflate is negotiated;
// `ws` refuses it ("RSV1 must be clear") and the relay's 25 s ping then kills the phone's leg every 25 s. So: no compression with clients.
test("a client leg never negotiates permessage-deflate, a host data leg still does, and compression-free clients still get big frames", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  const client = new WebSocket(`${relay.base}/socket.io/?EIO=4&transport=websocket`, { headers: { "x-9vibe-head": HEAD_A }, perMessageDeflate: true });
  try {
    const greeting = nextMessage(client);
    await opened(client);
    assert.equal(client.extensions, "", "a client that asks for permessage-deflate is not given it");
    await greeting;
    assert.ok(host.legs[0].extensions.includes("permessage-deflate"), "the host's data leg keeps compression");
    const big = Buffer.alloc(300_000, "a");
    client.send(big);
    const echoed = await nextMessage(client);
    assert.ok(echoed.isBinary && echoed.data.equals(big), "a 300 KB compressible frame crosses intact");
  } finally { client.terminate(); host.stop(); await relay.backend.close(); }
});

test("the control leg is its own server: tiny frames, no compression, one hello, and caps on sockets that have not authenticated", async () => {
  const relay = await startRelay({ overrides: { maxUnauthenticated: 2 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  try {
    const big = new WebSocket(`${relay.base}/relay/host`, { perMessageDeflate: true });
    const challenge = nextMessage(big);          // the server speaks first: listen before the socket opens
    await opened(big);
    assert.equal(big.extensions, "", "no permessage-deflate on the control leg");
    await challenge;
    const gone = closed(big);
    big.send(JSON.stringify({ t: "hello", head: HEAD_A, pad: "x".repeat(8 * 1024) }));
    assert.equal((await gone).code, 1009, "an 8 KB control frame is over the 4 KB limit");

    // Unauthenticated sockets are capped (2 here); the third is refused until one goes.
    const a = new WebSocket(`${relay.base}/relay/host`); await opened(a);
    const b = new WebSocket(`${relay.base}/relay/host`); await opened(b);
    assert.equal(await statusOf(new WebSocket(`${relay.base}/relay/host`)), 503);
    a.terminate();
    await sleep(100);
    assert.equal(relay.backend.hub.stats().unauthenticatedControl, 1);
    b.terminate();
  } finally { await relay.backend.close(); }
});

test("a second frame after a refused hello is not parsed (nothing runs after the decision)", async () => {
  const relay = await startRelay();
  const id = newIdentity();
  relay.register(HEAD_A, id);
  try {
    const ws = new WebSocket(`${relay.base}/relay/host`);
    const challenge = nextMessage(ws);
    await opened(ws);
    const nonce = JSON.parse((await challenge).data.toString()).nonce;
    ws.send(JSON.stringify({ t: "hello", head: HEAD_A, sig: crypto.randomBytes(64).toString("base64") }));
    // A valid hello right behind the bad one must not be honoured.
    ws.send(JSON.stringify({ t: "hello", head: HEAD_A, sig: proof(id, HEAD_A, nonce) }));
    assert.equal((await closed(ws)).code, 4401);
    assert.equal(relay.backend.hub.presence(HEAD_A), false);
    assert.equal(relay.backend.hub.stats().hostsAuthenticated, 0);
  } finally { await relay.backend.close(); }
});

test("control legs are rate limited per address", async () => {
  const relay = await startRelay({ trustProxy: true });
  try {
    let last = 0;
    for (let i = 0; i < 65; i++) { const ws = new WebSocket(`${relay.base}/relay/host`, { headers: { "x-real-ip": "203.0.113.99" } }); last = await statusOf(ws); ws.terminate(); }
    assert.equal(last, 429);
    const other = new WebSocket(`${relay.base}/relay/host`, { headers: { "x-real-ip": "203.0.113.98" } });
    assert.equal(await statusOf(other), 101, "another address is not affected");
    other.terminate();
  } finally { await relay.backend.close(); }
});

test("a data leg whose handshake is broken does not orphan the waiting client", async () => {
  const net = await import("node:net");
  const relay = await startRelay({ overrides: { pairMs: 60_000 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id, { answer: false });
  try {
    const c = connectClient(relay, HEAD_A);
    await opened(c);
    while (host.opens.length < 1) await sleep(5);
    const gone = closed(c);
    // An upgrade request with a valid id but no Sec-WebSocket-Key: ws refuses it and never calls back.
    const raw = net.connect(relay.port, "127.0.0.1");
    raw.on("error", () => {});
    raw.write(`GET /relay/data?id=${host.opens[0].id} HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n\r\n`);
    const { code } = await gone;
    assert.equal(code, 1013, "the client is told to retry at once, not left until the 60 s timer");
    // The client sees the close frame before the server's own close event has run: wait for the bookkeeping, do not race it.
    const settle = Date.now() + 2000;
    while (relay.backend.hub.stats().pending !== 0 && Date.now() < settle) await sleep(10);
    assert.equal(relay.backend.hub.stats().pending, 0);
    raw.destroy();
  } finally { host.stop(); await relay.backend.close(); }
});

test("a leg that stops answering pings is dropped (keepalive, with a short interval for the test)", async () => {
  const relay = await startRelay({ overrides: { pingMs: 60 } });
  const id = newIdentity();
  relay.register(HEAD_A, id);
  const host = await startHost(relay, HEAD_A, id);
  try {
    const c = connectClient(relay, HEAD_A);
    await nextMessage(c);
    c.pong = () => {};                 // this client answers no ping
    c._receiver.removeAllListeners("ping");
    c.on("ping", () => {});
    const t0 = Date.now();
    const { code } = await closed(c);
    assert.ok(Date.now() - t0 < 2000, `dropped after ${Date.now() - t0} ms`);
    assert.ok([1006, 1005, 1000, 1001].includes(code) || code >= 1000);
    await sleep(100);
    assert.equal(relay.backend.hub.stats().legs, 0, "the paired leg was released");
  } finally { host.stop(); await relay.backend.close(); }
});
