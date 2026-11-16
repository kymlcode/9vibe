// Smoke test of the DEPLOYED relay over the public internet, with a throwaway host identity and a local stand-in for the host's
// Socket.IO server. Registers a throwaway session, attaches a fake host through wss://, connects a client through the relay,
// checks frames both ways, then deletes the session. Touches no real host.
// Run: node shared/tools/relay-live-check.mjs https://9vibe.cc [--resolve <ip>]   (--resolve pins the address, like curl --resolve)
import assert from "node:assert/strict";
import crypto from "node:crypto";
import dns from "node:dns";
import { WebSocket, WebSocketServer } from "ws";

const base = process.argv[2];
if (!base?.startsWith("https://")) { console.error("usage: relay-live-check.mjs https://<backend host> [--resolve <ip>]"); process.exit(2); }
const pinIndex = process.argv.indexOf("--resolve");
const pinned = pinIndex > -1 ? process.argv[pinIndex + 1] : null;
const host = new URL(base).hostname;
// Without a pin, the system resolver is used. With one, every lookup of the backend's name returns that address.
const lookup = pinned ? (name, opts, cb) => (name === host ? (opts?.all ? cb(null, [{ address: pinned, family: 4 }]) : cb(null, pinned, 4)) : dns.lookup(name, opts, cb)) : undefined;
const wsBase = base.replace(/^https/, "wss");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pick = (alphabet, n) => Array.from(crypto.randomBytes(n), (b) => alphabet[b % alphabet.length]).join("");
const head = `sk-${pick("abcdefghijklmnopqrstuvwxyz0123456789", 8)}-${pick("abcdefghijklmnpqrstuvwxyz123456789", 8)}`;

const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
const pub = publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64");
const x25519 = crypto.generateKeyPairSync("x25519").publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64");
const signMutation = (fields) => {
  const field = (v) => { const s = v == null ? "" : String(v); return `${s.length}:${s}`; };
  const ts = Date.now();
  const payload = `9vibe-session-v1|${field(fields.apiKey)}${field(fields.tunnelUrl)}${field(fields.localIp)}${field(fields.expiryMinutes)}${field(ts)}`;
  return { ts, sig: crypto.sign(null, Buffer.from(payload), privateKey).toString("base64") };
};
const call = async (method, route, body) => {
  const r = await fetch(`${base}${route}`, { method, headers: { "Content-Type": "application/json" }, body: body ? JSON.stringify(body) : undefined});
  return { status: r.status, json: await r.json().catch(() => null) };
};
const steps = [];
const ok = (name) => { steps.push(name); console.log(`ok  ${name}`); };
const wsOpts = (extra = {}) => ({ lookup, handshakeTimeout: 15000, ...extra });
const next = (ws) => new Promise((resolve) => ws.once("message", (d, b) => resolve({ text: d.toString(), isBinary: b })));
const status = (ws) => new Promise((resolve) => { ws.once("unexpected-response", (_q, res) => resolve(res.statusCode)); ws.once("open", () => resolve(101)); ws.once("error", (e) => resolve(`error:${e.code || e.message}`)); });

const local = new WebSocketServer({ host: "127.0.0.1", port: 0 });
await new Promise((r) => local.once("listening", r));
local.on("connection", (ws) => { ws.send('0{"sid":"live"}'); ws.on("message", (d, b) => ws.send(b ? d : `echo:${d}`, { binary: b })); });
const opened = [];
let control = null;
try {
  assert.equal((await call("POST", "/api/session/create", { apiKey: head, hostPublicKey: pub, hostX25519Key: x25519 })).status, 200);
  ok("throwaway session registered");

  assert.equal(await status(new WebSocket(`${wsBase}/socket.io/?EIO=4&transport=websocket`, wsOpts({ headers: { "x-9vibe-head": head } }))), 503);
  ok("no host attached: the client gets 503 at the upgrade");
  assert.equal(await status(new WebSocket(`${wsBase}/socket.io/?EIO=4&transport=websocket`, wsOpts())), 400);
  ok("no routing header: 400");
  assert.equal(await status(new WebSocket(`${wsBase}/socket.io/?EIO=4&transport=websocket`, wsOpts({ headers: { "x-9vibe-head": `${head}-mnpqrstu` } }))), 400);
  ok("a key that carries a TAIL is refused: 400");

  control = new WebSocket(`${wsBase}/relay/host`, wsOpts());
  const ready = new Promise((resolve, reject) => {
    control.on("message", (raw) => {
      const m = JSON.parse(raw.toString());
      if (m.t === "challenge") {
        const sig = crypto.sign(null, Buffer.from(`9vibe-relay-v1|${head.length}:${head}${m.nonce.length}:${m.nonce}`), privateKey).toString("base64");
        control.send(JSON.stringify({ t: "hello", head, sig }));
      } else if (m.t === "ready") resolve();
      else if (m.t === "open") {
        const data = new WebSocket(`${wsBase}/relay/data?id=${m.id}`, wsOpts());
        const bridge = new WebSocket(`ws://127.0.0.1:${local.address().port}/`);
        opened.push(data, bridge);
        const waiting = [];
        data.on("message", (d, b) => (bridge.readyState === WebSocket.OPEN ? bridge.send(d, { binary: b }) : waiting.push([d, b])));
        bridge.on("open", () => waiting.splice(0).forEach(([d, b]) => bridge.send(d, { binary: b })));
        const back = [];   // the local server greets first, usually before the data leg (TLS, over the internet) is open
        bridge.on("message", (d, b) => (data.readyState === WebSocket.OPEN ? data.send(d, { binary: b }) : back.push([d, b])));
        data.on("open", () => back.splice(0).forEach(([d, b]) => data.send(d, { binary: b })));
        data.on("close", () => bridge.terminate());
        bridge.on("close", () => data.terminate());
      }
    });
    control.once("close", (code, reason) => reject(new Error(`control closed ${code} ${reason}`)));
    control.once("error", reject);
  });
  await ready;
  ok("host control leg authenticated over wss (Ed25519 proof)");

  const client = new WebSocket(`${wsBase}/socket.io/?EIO=4&transport=websocket`, wsOpts({ headers: { "x-9vibe-head": head } }));
  opened.push(client);
  assert.equal((await next(client)).text, '0{"sid":"live"}');
  ok("a client reaches the host's server through https://… and gets its first frame");
  const t0 = Date.now();
  client.send("ping");
  assert.equal((await next(client)).text, "echo:ping");
  const rtt = Date.now() - t0;
  client.send(crypto.randomBytes(512 * 1024));
  const bin = await next(client);
  assert.ok(bin.isBinary && bin.text.length > 0);
  ok(`text and a 512 KB binary frame round-trip (one text round trip took ${rtt} ms)`);

  const refused = new WebSocket(`${wsBase}/relay/data?id=${"0".repeat(32)}`, wsOpts());
  assert.equal(await status(refused), 404);
  ok("a data leg with an unknown id is refused: 404");
  const stranger = new WebSocket(`${wsBase}/relay/host`, wsOpts());
  const strangerClosed = await new Promise((resolve) => { stranger.once("message", (raw) => { stranger.send(JSON.stringify({ t: "hello", head, sig: crypto.randomBytes(64).toString("base64") })); }); stranger.once("close", (code) => resolve(code)); });
  assert.equal(strangerClosed, 4401);
  ok("a control leg with a bad signature is closed: 4401");
  client.close(1000, "done");
  await sleep(200);
} finally {
  for (const ws of opened) ws.terminate();
  control?.terminate();
  local.close();
  const del = await call("DELETE", "/api/session/delete", { apiKey: head, ...signMutation({ apiKey: head }) });
  console.log(`cleanup: session/delete -> ${del.status}`);
}
console.log(`${steps.length} checks passed against ${base}`);
process.exit(0);
