// Which way to the relay: through a proxy program or past it, and the real address behind a made-up one.
// Run: (cd host && node test/relayRoute.test.mjs)
import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

const HOME = fs.mkdtempSync(path.join(os.tmpdir(), "relay-route-test-"));
process.env.HOME = HOME;
process.env.VIBE9_HOME = path.join(HOME, ".9vibe");
test.after(() => fs.rmSync(HOME, { recursive: true, force: true }));

const { createRelayRoute, dialOptions, measureRoundTrip } = await import("../cli/tunnel/relayRoute.js");
const { RELAY_ROUTE } = await import("../cli/tunnel/constants.js");
const { createRelayClient } = await import("../cli/tunnel/relayClient.js");
const { resolveReal } = await import("../lib/publicDns.js");

const PROXIED = { proxied: true, hasGlobalV6: false, addresses: ["192.0.2.5", "192.0.2.6"] };
const settled = () => new Promise((r) => setTimeout(r, 5));

function setup({ times, state = PROXIED, resolve = async () => "198.51.100.1", relayUrl = "wss://relay.invalid" }) {
  const t = { state, times, asked: 0, clock: 0 };
  t.route = createRelayRoute({
    relayUrl, resolve, network: () => t.state, now: () => t.clock,
    measure: async (_origin, way) => {
      t.asked++;
      const time = t.times[way?.localAddress || "system"];
      if (time === undefined) throw new Error("no answer");
      return time;
    }
  });
  return t;
}

test("the quicker way wins: past the proxy, out of the best card, to the real address", async () => {
  const t = setup({ times: { system: 185, "192.0.2.5": 99, "192.0.2.6": 95 } });
  await t.route.ready;
  const { options } = t.route.dial();
  assert.equal(options.localAddress, "192.0.2.6");
  options.lookup("relay.invalid", { all: true }, (_e, list) => assert.deepEqual(list, [{ address: "198.51.100.1", family: 4 }]));
  options.lookup("relay.invalid", {}, (_e, address, family) => assert.deepEqual([address, family], ["198.51.100.1", 4]));
});

test("through the proxy when that is quicker, when the cards do not get out, or when the real address is unknown", async () => {
  const quicker = setup({ times: { system: 60, "192.0.2.5": 300 } });
  const blocked = setup({ times: { system: 185 } });
  const nobody = setup({ times: {} });
  const unknown = setup({ times: { system: 185, "192.0.2.5": 9 }, resolve: async () => { throw new Error("no DNS"); } });
  for (const t of [quicker, blocked, nobody, unknown]) {
    await t.route.ready;
    assert.deepEqual(t.route.dial().options, {});
  }
});

test("without a proxy program, or with a relay given as an address, nothing is asked", async () => {
  for (const t of [setup({ times: {}, state: { ...PROXIED, proxied: false } }), setup({ times: {}, relayUrl: "ws://127.0.0.1:9" })]) {
    await t.route.ready;
    assert.deepEqual(t.route.dial().options, {});
    assert.equal(t.asked, 0);
  }
});

test("another network: the system's way at once, then compared again", async () => {
  const t = setup({ times: { system: 185, "192.0.2.5": 95, "203.0.113.9": 20 } });
  await t.route.ready;
  t.state = { ...PROXIED, addresses: ["203.0.113.9"] };
  assert.deepEqual(t.route.dial().options, {}, "the old card is gone");
  await settled();
  assert.equal(t.route.dial().options.localAddress, "203.0.113.9");
});

test("a way that fails is left until the next comparison, which comes by itself", async () => {
  const t = setup({ times: { system: 185, "192.0.2.5": 95 } });
  await t.route.ready;
  t.route.dial().failed();
  assert.deepEqual(t.route.dial().options, {});
  await settled();
  assert.deepEqual(t.route.dial().options, {}, "not at once again");
  t.clock = RELAY_ROUTE.refreshMs + 1;
  t.route.dial();
  await settled();
  assert.equal(t.route.dial().options.localAddress, "192.0.2.5");
});

test("a connection that took the system's way says nothing against the other one", async () => {
  const t = setup({ times: { system: 185, "192.0.2.5": 95 } });
  const early = t.route.dial();      // before the comparison is done
  await t.route.ready;
  early.failed();
  assert.equal(t.route.dial().options.localAddress, "192.0.2.5");
});

test("the round trip is timed on one connection, and silence ends", async () => {
  let connections = 0;
  const server = http.createServer((_req, res) => res.end("ok")).on("connection", () => connections++);
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const origin = new URL(`http://relay.invalid:${server.address().port}`);
  const time = await measureRoundTrip(origin, { localAddress: "127.0.0.1", address: "127.0.0.1" });
  assert.ok(time > 0 && time < 1000);
  assert.equal(connections, 1);
  server.removeAllListeners("request");
  server.on("request", (_req, res) => { res.statusCode = 502; res.end(); });
  await assert.rejects(measureRoundTrip(origin, { localAddress: "127.0.0.1", address: "127.0.0.1" }), /502/);
  server.close();
  await assert.rejects(measureRoundTrip(origin, { localAddress: "127.0.0.1", address: "127.0.0.1" }));
});

test("the relay client waits for the first comparison, dials that way, and reports a way that does not open", async () => {
  const t = { options: 0, failed: 0 };
  let decide;
  const route = {
    ready: new Promise((r) => { decide = r; }),
    dial: () => { t.options++; return { options: dialOptions({ localAddress: "127.0.0.1", address: "127.0.0.1" }), failed: () => { t.failed++; } }; }
  };
  const busy = http.createServer();
  busy.on("upgrade", (_req, socket) => { t.reached = true; socket.end("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"); });
  await new Promise((r) => busy.listen(0, "127.0.0.1", r));
  const { port } = busy.address();
  const client = createRelayClient({ relayUrl: `ws://relay.invalid:${port}`, localPort: 9, getHead: () => "sk-abcd1234-qrstuvwx", sign: () => "", route, timing: { baseMs: 20, maxMs: 20, jitter: 0 } });
  try {
    await settled();
    assert.equal(t.options, 0);
    decide();
    await new Promise((r) => setTimeout(r, 60));
    assert.ok(t.reached, "a name nobody knows is reached through the given way");
    assert.equal(t.failed, 0, "a busy relay says nothing against the way");
    await new Promise((r) => busy.close(r));
    await new Promise((r) => setTimeout(r, 60));
    assert.ok(t.failed > 0);
  } finally {
    client.stop();
  }
});

test("a comparison that hangs is not waited for, and stop() during the wait leaves nothing", async () => {
  const dials = [];
  const route = { ready: new Promise(() => {}), dial: () => { dials.push(Date.now()); return { options: {}, failed: () => {} }; } };
  const make = () => createRelayClient({ relayUrl: "ws://127.0.0.1:9", localPort: 9, getHead: () => "sk-abcd1234-qrstuvwx", sign: () => "", route, timing: { baseMs: 60_000, jitter: 0 } });
  const stopped = make();
  stopped.stop();
  const began = Date.now();
  const client = make();
  await new Promise((r) => setTimeout(r, RELAY_ROUTE.firstWaitMs + 300));
  client.stop();
  assert.equal(dials.length, 1);
  assert.ok(dials[0] - began >= RELAY_ROUTE.firstWaitMs - 50);
});

test("a data leg that meets silence speaks against its way", async () => {
  const { WebSocketServer } = await import("ws");
  let failed = 0;
  const relay = http.createServer();
  const control = new WebSocketServer({ noServer: true });
  const silent = [];
  relay.on("upgrade", (req, socket, head) => {
    if (!req.url.startsWith("/relay/host")) return silent.push(socket);
    control.handleUpgrade(req, socket, head, (ws) => ws.send(JSON.stringify({ t: "open", id: "0".repeat(32), ip: "198.51.100.7" })));
  });
  await new Promise((r) => relay.listen(0, "127.0.0.1", r));
  const route = { ready: Promise.resolve(), dial: () => ({ options: {}, failed: () => { failed++; } }) };
  const local = http.createServer();
  const localLegs = new WebSocketServer({ server: local });
  await new Promise((r) => local.listen(0, "127.0.0.1", r));
  const client = createRelayClient({ relayUrl: `ws://127.0.0.1:${relay.address().port}`, localPort: local.address().port, getHead: () => "sk-abcd1234-qrstuvwx", sign: () => "", route, timing: { bridgeOpenTimeoutMs: 200 } });
  try {
    for (let i = 0; i < 40 && !failed; i++) await new Promise((r) => setTimeout(r, 20));
    assert.equal(silent.length, 1);
    assert.equal(failed, 1);
  } finally {
    client.stop();
    localLegs.close();
    local.close();
    for (const socket of silent) socket.destroy();
    relay.close();
  }
});

test("a made-up address is replaced by a real one from outside, and a real one is kept", async () => {
  const never = () => { throw new Error("must not ask"); };
  assert.equal(await resolveReal("a.invalid", { lookup: async () => ({ address: "198.51.100.9" }), request: never }), "198.51.100.9");
  const answers = (Answer) => async () => ({ ok: true, json: async () => ({ Answer }) });
  const lookup = async () => ({ address: "198.18.0.40" });
  assert.equal(await resolveReal("a.invalid", { lookup, request: answers([{ type: 5, data: "b.invalid." }, { type: 1, data: "198.51.100.1" }]) }), "198.51.100.1");
  await assert.rejects(resolveReal("a.invalid", { lookup, request: answers([{ type: 1, data: "198.18.0.40" }]) }));
  await assert.rejects(resolveReal("a.invalid", { lookup, request: async () => ({ ok: false, status: 500 }) }));
  await assert.rejects(resolveReal("a.invalid", { lookup: async () => { throw new Error("down"); }, request: never }), /down/);
});
