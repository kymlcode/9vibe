// The direct connection: offer and answer over an admitted socket, then this host's HTTP server over DataChannels.
// A real WebRTC link between two peers of this process; nothing leaves the computer (no STUN server is asked).
// Run: node shared/tools/run-tests.mjs . host --only directLink
import { test, before, after, afterEach } from "node:test";
import assert from "node:assert/strict";
import { EventEmitter, once } from "node:events";
import dgram from "node:dgram";
import fs from "node:fs";
import http from "node:http";
import { createRequire } from "node:module";
import path from "node:path";
import { WebSocket, WebSocketServer } from "ws";
import { createRouter } from "../lib/router.js";
import { LOG_CONFIG, PATHS } from "../lib/constants.js";
import { directAnswerPayload, getHostPublicKeyB64, verifySig } from "../lib/hostKey.js";
import { DIRECT_LINK } from "../lib/transportConstants.js";
import { DirectLinks, createStreamServer, describeCandidates } from "../transport/directLink.js";
import { DataChannelSocket, peerAddress } from "../transport/DataChannelSocket.js";
import { HELLO, HEARD, HolePunch, isPublicAddress, portDistance, probeOrder, punchKind, punchPacket } from "../transport/holePunch.js";
import { chooseNetwork, describeNetwork, isStunAnswer } from "../transport/stunProbe.js";

const ndc = createRequire(import.meta.url)("node-datachannel");
const DEVICE = "device-aaaa";
let server, wss, links, enabled = true, openPunch;
const addresses = [];
const clients = [];

before(() => {
  const send = (res) => res.end("ok");
  server = http.createServer(createRouter([
    { path: "/api/health", method: "GET", public: true, handler: (req, res) => { addresses.push(req.socket.remoteAddress); send(res); } },
    { path: "/api/key/local", method: "GET", handler: (req, res) => send(res) }
  ], { fallback: (req, res) => { res.writeHead(404); res.end(); } }));
  wss = new WebSocketServer({ server });
  wss.on("connection", (ws) => ws.on("message", (data) => ws.send(data)));
  links = new DirectLinks({
    onStream: (stream) => server.emit("connection", stream),
    isEnabled: () => enabled,
    network: async () => ({ stun: null, bindAddress: undefined }),
    openPunch: () => openPunch(),
    mayProbe: (address) => address === "127.0.0.1"
  });
});

afterEach(() => {
  enabled = true;
  links.closeAll("test over");
  for (const pc of clients.splice(0)) pc.close();
});

after(() => {
  wss.close();
  server.close();
  ndc.cleanup();
});

/** The admitted Socket.IO connection, both ends: what the host sends comes out of `sent`. */
function admittedSocket(device = DEVICE) {
  const sent = new EventEmitter();
  const socket = new EventEmitter();
  socket.connected = true;
  socket.id = "s1";
  const handlers = new EventEmitter();
  socket.on = (event, fn) => { handlers.on(event, fn); return socket; };
  socket.emit = (event, data) => sent.emit(event, data);
  links.register(socket, device);
  return {
    sent, socket,
    say: (event, data) => handlers.emit(event, data),
    ask: (event, data) => new Promise((resolve) => handlers.emit(event, data, resolve))
  };
}

async function dial({ relay = admittedSocket(), id = `link-${Math.random().toString(16).slice(2, 10)}`, config = {}, onlyFrom = null } = {}) {
  const pc = new ndc.PeerConnection("phone", { iceServers: [], ...config });
  clients.push(pc);
  const early = [];
  let answered = false;
  relay.sent.on("direct:ice", (c) => {
    if (c.id !== id || onlyFrom) return;
    if (answered) pc.addRemoteCandidate(c.candidate, c.mid);
    else early.push(c);
  });
  const offer = new Promise((resolve) => pc.onLocalDescription((sdp) => resolve(sdp)));
  const own = [];
  pc.onLocalCandidate((candidate, mid) => own.push({ id, candidate, mid }));
  const opened = [];
  const open = () => {
    const channel = pc.createDataChannel("stream");
    const ready = new Promise((resolve) => channel.onOpen(resolve));
    opened.push(channel);
    return ready.then(() => new DataChannelSocket(channel, "192.0.2.1"));
  };
  const first = open();
  const sdp = await offer;
  const reply = await relay.ask("direct:offer", { v: 1, id, sdp });
  if (!reply.success) return { reply, relay, id };
  pc.setRemoteDescription(reply.sdp, "answer");
  answered = true;
  if (onlyFrom) pc.addRemoteCandidate(`candidate:1 1 UDP 1694498815 ${onlyFrom.address} ${onlyFrom.port} typ srflx raddr 0.0.0.0 rport 0`, "0");
  for (const c of early) pc.addRemoteCandidate(c.candidate, c.mid);
  await new Promise((r) => setTimeout(r, 50));
  if (!onlyFrom) for (const c of own) relay.say("direct:ice", c);
  return { pc, sdp, reply, relay, id, open, stream: await first };
}

const get = (stream, path, headers = {}) => new Promise((resolve, reject) => {
  const agent = Object.assign(new http.Agent(), { createConnection: () => stream });
  http.get({ path, headers: { host: "127.0.0.1", ...headers }, agent }, (res) => {
    res.resume();
    res.on("end", () => resolve(res.statusCode));
  }).on("error", reject);
});

test("the host signs its answer for exactly this offer", async () => {
  const { sdp, reply } = await dial();
  const key = getHostPublicKeyB64();
  assert.ok(verifySig(key, directAnswerPayload(sdp, reply.sdp), reply.sig));
  assert.ok(!verifySig(key, directAnswerPayload(`${sdp} `, reply.sdp), reply.sig));
  assert.ok(!verifySig(key, reply.sdp, reply.sig));
});

test("the signed text is the one the app checks (the same values are in ios/VibeDirect)", () => {
  const text = directAnswerPayload("v=0\r\noffer\r\n", "v=0\r\nanswer\r\n");
  assert.ok(verifySig("6kpsY+KcUgq+9VB7Ey7F+ZVHdq6+vnuSQh7qaRRG0iw=", text,
    "soBsHH8CaESD3R3zf0cX5Xkoegc5FaEqeyzCsuwQKLOAa8OHInWhfBV5imGECcAFThDXrWtrTF2Hx8sbEZMDCw=="));
});

test("a request over the link is one from outside: no private route, even when it says it is local", async () => {
  const { stream, open } = await dial();
  assert.equal(await get(stream, "/api/health"), 200);
  assert.notEqual(addresses.at(-1), undefined);
  assert.ok(!/^(127\.|::1|::ffff:127)/.test(addresses.at(-1)), addresses.at(-1));
  assert.equal(await get(await open(), "/api/key/local"), 403);
  assert.equal(await get(await open(), "/api/key/local", { origin: "http://localhost:2308", "x-forwarded-for": "127.0.0.1" }), 403);
});

test("megabytes in both directions arrive whole and in order", async () => {
  const { stream } = await dial();
  const ws = new WebSocket("ws://127.0.0.1/", { createConnection: () => stream, perMessageDeflate: false });
  await once(ws, "open");
  const data = Buffer.alloc(6 * 1024 * 1024);
  for (let i = 0; i < data.length; i += 4) data.writeUInt32LE(i, i);
  ws.send(data);
  const [back] = await once(ws, "message");
  assert.ok(data.equals(back));
  ws.terminate();
});

test("closing a stream closes it on the host, and the link can carry the next one", async () => {
  const { stream, open } = await dial();
  const connected = once(wss, "connection");
  const ws = new WebSocket("ws://127.0.0.1/", { createConnection: () => stream });
  const [hostSide] = await connected;
  const closed = once(hostSide, "close");
  ws.on("error", () => {});
  ws.terminate();
  await closed;
  assert.equal(links.size, 1);
  assert.equal(await get(await open(), "/api/health"), 200);
});

test("with remote access off nothing is answered, and switching it off ends what runs", async () => {
  const { stream } = await dial();
  const gone = once(stream, "close");
  links.closeAll("remote access is off");
  await gone;
  assert.equal(links.size, 0);
  enabled = false;
  assert.equal((await dial()).reply.success, false);
});

test("closing one device leaves the others", async () => {
  await dial();
  await dial({ relay: admittedSocket("device-bbbb") });
  links.closeAll("device disconnected", DEVICE);
  assert.equal(links.size, 1);
});

test("a device has at most two links; the oldest goes", async () => {
  const first = await dial();
  const gone = once(first.stream, "close");
  await dial();
  assert.equal(links.size, 2);
  await dial();
  await gone;
  assert.equal(links.size, 2);
});

test("attempts the device gave up take no place from the link that works", async () => {
  const relay = admittedSocket();
  const working = await dial({ relay });
  let gone = false;
  working.stream.once("close", () => { gone = true; });
  for (const id of ["given-up-1", "given-up-2", "given-up-3"]) {
    const pc = new ndc.PeerConnection(id, { iceServers: [] });
    clients.push(pc);
    const offer = new Promise((resolve) => pc.onLocalDescription((sdp) => resolve(sdp)));
    pc.createDataChannel("stream");
    const asked = relay.ask("direct:offer", { v: 1, id, sdp: await offer });
    if (id === "given-up-3") relay.say("direct:close", { id });            // while the host still looks at its network
    assert.equal((await asked).success, id !== "given-up-3");
    if (id === "given-up-2") {
      relay.say("direct:close", { id });
      assert.equal(links.size, 1);
    }
  }
  relay.say("direct:close", undefined);
  await new Promise((r) => setTimeout(r, 50));
  assert.equal(gone, false);
  assert.equal(links.size, 1);
});

test("the streams reach Socket.IO and no route", async () => {
  const upgraded = [];
  const own = createStreamServer({ handleUpgrade: (req, stream) => { upgraded.push(req.url); stream.destroy(); } });
  const direct = new DirectLinks({ onStream: (s) => own.emit("connection", s), isEnabled: () => true, network: async () => ({ stun: null }) });
  const before = links;
  links = direct;
  try {
    const { stream, open } = await dial();
    assert.equal(await get(stream, "/api/health"), 403);
    for (const path of ["/socket.io/?EIO=4&transport=websocket", "/browser-relay"]) {
      const next = await open();
      const ws = new WebSocket(`ws://127.0.0.1${path}`, { createConnection: () => next });
      ws.on("error", () => {}); // `once` would reject with it
      await new Promise((r) => ws.on("close", r));
    }
    assert.deepEqual(upgraded, ["/socket.io/?EIO=4&transport=websocket"]);
  } finally {
    direct.closeAll("test over");
    links = before;
  }
});

test("useless offers are refused and leave nothing behind", async () => {
  const relay = admittedSocket();
  for (const data of [undefined, null, {}, { id: "x", sdp: "v=0" }, { id: "link-00000001" }, { id: "link-00000001", sdp: 5 },
    { id: "link-00000001", sdp: "a".repeat(DIRECT_LINK.maxSdpBytes + 1) }, { id: "link-00000001", sdp: "not an offer" }]) {
    assert.equal((await relay.ask("direct:offer", data)).success, false, JSON.stringify(data)?.slice(0, 80));
  }
  relay.say("direct:ice", undefined);
  relay.say("direct:ice", { id: "nobody", candidate: "a=candidate:1 1 UDP 1 192.0.2.1 9 typ host" });
  assert.equal(links.size, 0);
});

test("a peer's address is never this computer's own", () => {
  for (const a of ["127.0.0.1", "127.8.9.1", "::1", "0:0:0:0:0:0:0:1", "::ffff:127.0.0.1", "::ffff:7f00:1", "", null, undefined, "localhost", "x"]) {
    assert.equal(peerAddress(a), "0.0.0.0", String(a));
  }
  assert.equal(peerAddress("192.168.1.7"), "192.168.1.7");
  assert.equal(peerAddress("2001:DB8::7%en0"), "2001:db8::7");
});

test("a stream waits while the channel is full and goes on from where it was", () => {
  const channel = fakeChannel();
  const stream = new DataChannelSocket(channel, "192.0.2.1");
  const size = DIRECT_LINK.bufferHighBytes * 3;
  let done = false;
  stream.write(Buffer.alloc(size, 7), () => { done = true; });
  assert.ok(channel.buffered <= DIRECT_LINK.bufferHighBytes + DIRECT_LINK.messageBytes);
  assert.ok(stream.writableLength > 0);
  for (let i = 0; i < 10 && channel.buffered; i++) channel.drain();
  assert.equal(channel.total, size);
  return new Promise((r) => setImmediate(r)).then(() => assert.ok(done));
});

function fakeChannel() {
  const on = {};
  return {
    buffered: 0, total: 0,
    setBufferedAmountLowThreshold() {}, onBufferedAmountLow(f) { on.low = f; }, onMessage() {}, onError() {}, onClosed() {}, close() {},
    bufferedAmount() { return this.buffered; },
    sendMessageBinary(b) { this.buffered += b.length; this.total += b.length; },
    drain() { this.buffered = 0; on.low(); }
  };
}

test("a proxy program's network card is recognised", () => {
  const card = (address, family = "IPv4", internal = false) => ({ address, family, internal });
  assert.deepEqual(describeNetwork({ lo0: [card("127.0.0.1", "IPv4", true)], en0: [card("192.168.1.5"), card("fe80::1", "IPv6")], utun9: [card("198.18.0.1")] }),
    { proxied: true, hasGlobalV6: false, addresses: ["192.168.1.5"] });
  assert.deepEqual(describeNetwork({ en0: [card("10.0.0.5"), card("2001:db8::1", "IPv6")], en1: [card("169.254.3.4")] }),
    { proxied: false, hasGlobalV6: true, addresses: ["10.0.0.5"] });
});

test("the STUN server that answers is used; none is not a failure", async () => {
  const stun = dgram.createSocket("udp4");
  stun.on("message", (m, from) => stun.send(Buffer.concat([Buffer.from([1, 1, 0, 0]), m.subarray(4, 20)]), from.port, from.address));
  await new Promise((r) => stun.bind(0, "127.0.0.1", r));
  const silent = dgram.createSocket("udp4");
  await new Promise((r) => silent.bind(0, "127.0.0.1", r));
  const network = { proxied: true, hasGlobalV6: false, addresses: ["127.0.0.1"] };
  const at = (socket) => ({ host: "127.0.0.1", port: socket.address().port });
  assert.deepEqual(await chooseNetwork({ servers: [at(silent), at(stun)], timeoutMs: 500, network }),
    { stun: `stun:127.0.0.1:${stun.address().port}`, bindAddress: "127.0.0.1" });
  assert.deepEqual(await chooseNetwork({ servers: [at(silent)], timeoutMs: 100, network }), { stun: null, bindAddress: undefined });
  assert.ok(!isStunAnswer(Buffer.from("short"), Buffer.alloc(12)));
  stun.close();
  silent.close();
});

test("the log says which kinds of addresses were tried, and no address", () => {
  const line = (ip, port, type) => `a=candidate:1 1 UDP 1 ${ip} ${port} typ ${type}`;
  assert.equal(describeCandidates([]), "none");
  const text = describeCandidates([line("192.0.2.1", 5000, "host"), line("2001:db8::7", 5001, "host"),
    line("198.51.100.7", 6001, "srflx"), line("198.51.100.7", 6002, "srflx"), line("198.51.100.7", 6002, "srflx")]);
  assert.equal(text, "host4, host6, srflx4 x2 (2 ports)");
  assert.equal(describeCandidates([line("192.0.2.1", 5000, "forged\nline")]), "other4");
});

// --- hole punch ---

/** A STUN server on this computer. `lie(port)` is the port it claims to see. */
async function stunServer(t, lie = (port) => port) {
  const socket = dgram.createSocket("udp4");
  socket.on("message", (request, from) => {
    const answer = Buffer.alloc(32);
    answer.writeUInt16BE(0x0101, 0);
    answer.writeUInt16BE(12, 2);
    request.copy(answer, 4, 4, 20);
    answer.writeUInt16BE(0x0020, 20);
    answer.writeUInt16BE(8, 22);
    answer[25] = 1;
    answer.writeUInt16BE(lie(from.port) ^ 0x2112, 26);
    answer.writeUInt32BE((0x7f000001 ^ 0x2112a442) >>> 0, 28);
    socket.send(answer, from.port, from.address);
  });
  socket.bind(0, "127.0.0.1");
  await once(socket, "listening");
  t.after(() => socket.close());
  return { host: "127.0.0.1", port: socket.address().port };
}

const opener = (servers) => () => HolePunch.open({ servers });

/** A device's port. It answers what comes in and says nothing before: what it said would not get through to this computer. */
async function devicePort(t) {
  const socket = dgram.createSocket("udp4");
  socket.bind(0, "127.0.0.1");
  await once(socket, "listening");
  const device = { port: socket.address().port, socket, close: () => new Promise((r) => { device.closed ??= socket.close(r); }) };
  t.after(() => device.closed || socket.close());
  return device;
}

const metBy = (device, { port, token }) => new Promise((resolve) => {
  const secret = Buffer.from(token, "hex");
  device.socket.on("message", (message) => {
    const kind = punchKind(message, secret);
    if (kind === HELLO) device.socket.send(punchPacket(HELLO, secret), port, "127.0.0.1");
    if (kind === HEARD) resolve();
  });
});

test("a pair of ports is found by probing, and the link runs over exactly that pair", async (t) => {
  openPunch = opener([await stunServer(t), await stunServer(t)]);
  const relay = admittedSocket();
  const device = await devicePort(t);
  const id = "punched-link-1";
  const reply = await relay.ask("direct:punch", { v: 1, id, addresses: ["127.0.0.1"], ports: [device.port - 7] });
  assert.equal(reply.success, true, reply.error);
  await metBy(device, reply);
  await device.close();
  const { stream, pc } = await dial({
    relay, id, onlyFrom: { address: "127.0.0.1", port: reply.port },
    config: { bindAddress: "127.0.0.1", portRangeBegin: device.port, portRangeEnd: device.port }
  });
  assert.equal(await get(stream, "/api/health"), 200);
  const pair = pc.getSelectedCandidatePair();
  assert.equal(pair.local.port, device.port);
  assert.equal(pair.remote.port, reply.port);
  // What the device reports is only for the log, and nonsense is nothing.
  fs.mkdirSync(PATHS.LOGS, { recursive: true });
  for (const data of [null, { id }, { id, received: "1", lost: 0 }, { id, received: 5, lost: -1 }, { id, received: 98, lost: 2 }, { id, received: 98, lost: 2 }]) relay.say("direct:stats", data);
  const log = fs.readFileSync(path.join(PATHS.LOGS, LOG_CONFIG.fileName), "utf8").split("\n").filter((line) => line.includes("on the way: ") && line.includes(`link=${id.slice(0, 8)}`));
  assert.equal(log.length, 1, log.join("\n"));
  assert.match(log[0], /98 packets arrived, 2\.0% lost/);
});

test("without a pair the offer is refused, and giving up frees the port", async (t) => {
  openPunch = opener([await stunServer(t), await stunServer(t)]);
  const relay = admittedSocket();
  const ask = (id) => relay.ask("direct:punch", { v: 1, id, addresses: ["127.0.0.1"], ports: [] });
  assert.equal((await ask("not-met-1")).success, true);
  const { reply } = await dial({ relay, id: "not-met-1" });
  assert.deepEqual(reply, { success: false, error: "not met" });

  const second = await ask("not-met-2");
  relay.say("direct:close", { id: "not-met-2" });
  await new Promise((r) => setTimeout(r, 50));
  const again = dgram.createSocket("udp4");
  again.bind(second.port, "127.0.0.1");
  await once(again, "listening");
  again.close();
});

test("one punch per device, and none for a network that gives every destination another port", async (t) => {
  const honest = await stunServer(t);
  openPunch = opener([honest, await stunServer(t)]);
  const relay = admittedSocket();
  const ask = (id, more) => relay.ask("direct:punch", { v: 1, id, addresses: ["127.0.0.1"], ports: [5000], ...more });
  assert.equal((await ask("punch-aaa")).success, true);
  assert.equal((await ask("punch-bbb")).success, true);
  assert.equal(links._punches.size, 1);
  links.closeAll("off");
  assert.equal(links._punches.size, 0);

  openPunch = opener([honest, await stunServer(t, (port) => port ^ 1)]);
  assert.equal((await ask("punch-ccc")).error, "hard NAT");
  assert.equal(links._punches.size, 0);
  enabled = false;
  assert.equal((await ask("punch-ddd")).error, "remote access is off");
});

test("a punch needs a public address, and does not wait when no STUN server can be found", async () => {
  openPunch = opener([{ host: "nowhere.invalid", port: 3478 }]);
  const reply = await admittedSocket().ask("direct:punch", { v: 1, id: "punch-fff", addresses: ["127.0.0.1"], ports: [] });
  assert.deepEqual(reply, { success: false, error: "no public address" });
});

test("only public addresses are ever probed, and nonsense is refused", async () => {
  openPunch = () => assert.fail("must not be opened");
  const relay = admittedSocket();
  const ask = (data) => relay.ask("direct:punch", { v: 1, id: "punch-eee", addresses: ["127.0.0.1"], ports: [], ...data });
  for (const addresses of [undefined, [], "127.0.0.1", ["192.168.1.1"], ["127.0.0.1", "127.0.0.1", "127.0.0.1"], [7]]) assert.equal((await ask({ addresses })).error, "bad address");
  for (const ports of [undefined, 5, [0], [70000], ["5"], Array(9).fill(5)]) assert.equal((await ask({ ports })).error, "bad ports");
  assert.equal((await ask({ id: "x" })).error, "bad id");
  for (const address of ["10.1.2.3", "100.64.0.1", "127.0.0.1", "169.254.1.1", "172.31.0.1", "192.168.0.1", "198.18.0.5", "224.0.0.1", "255.255.255.255", "0.0.0.0", "::1", "2001:db8::1", "a.example", "", undefined, 5]) {
    assert.equal(isPublicAddress(address), false, String(address));
  }
  for (const address of ["1.1.1.1", "8.8.8.8", "172.32.0.1", "100.128.0.1"]) assert.equal(isPublicAddress(address), true, address);
});

test("ports near the ones that were seen are among the first, each once, and only real ones", () => {
  const order = probeOrder([1030, 40000], { probes: 300, nearProbes: 100 });
  const early = order.slice(0, 220);
  for (const near of [1031, 1029, 40001, 39999, 40025]) assert.ok(early.includes(near), String(near));
  assert.ok(early.filter((port) => Math.abs(port - 40000) > 100 && port > 1200).length > 80, "and others as often");
  assert.equal(new Set(order).size, 300);
  assert.ok(order.every((port) => port >= 1024 && port <= 65535));
  assert.equal(probeOrder([], { probes: 300, nearProbes: 100 }).length, 300);
  assert.equal(portDistance(40010, [1030, 40000]), 10);
  assert.equal(portDistance(40010, []), null);
});

test("a packet without the token is nobody's", () => {
  const token = Buffer.alloc(16, 7);
  assert.equal(punchKind(punchPacket(HELLO, token), token), HELLO);
  assert.equal(punchKind(punchPacket(HEARD, token), Buffer.alloc(16, 8)), 0);
  assert.equal(punchKind(Buffer.from("hello"), token), 0);
  // The same bytes are in ios/VibeDirect (HolePunchTests).
  assert.equal(punchPacket(HELLO, Buffer.from("000102030405060708090a0b0c0d0e0f", "hex")).toString("hex"), "f956485001000102030405060708090a0b0c0d0e0f");
});
