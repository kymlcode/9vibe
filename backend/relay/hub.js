// The relay hub (docs/relay-design.md): pairs a client's WebSocket with a data leg that the host opens on request, and copies
// frames between them without looking inside. One process, state in memory.
import crypto from "node:crypto";
import { WebSocket, WebSocketServer } from "ws";
import { clientIpOf } from "../clientIp.js";
import {
  RELAY_BACKPRESSURE_POLL_MS, RELAY_CLIENT_PATHS, RELAY_CLOSE, RELAY_CONTROL_MAX_PAYLOAD, RELAY_CONTROL_NEW_CONNECTIONS, RELAY_DATA_PATH,
  RELAY_DEFLATE, RELAY_EARLY_BYTES_MAX, RELAY_EARLY_FRAMES_MAX, RELAY_HEAD_HEADER, RELAY_HEAD_PATTERN, RELAY_HEAD_QUERY,
  RELAY_HELLO_TIMEOUT_MS, RELAY_HIGH_WATER_BYTES, RELAY_HOST_PATH, RELAY_LINGER_TERMINATE_MS, RELAY_LOW_WATER_BYTES,
  RELAY_MAX_CLIENT_LEGS_TOTAL, RELAY_MAX_LEGS_PER_ADDRESS, RELAY_MAX_LEGS_PER_HEAD, RELAY_MAX_PAYLOAD, RELAY_MAX_PENDING_PER_HEAD,
  RELAY_MAX_UNAUTHENTICATED_CONTROL, RELAY_NEW_CONNECTIONS, RELAY_PAIR_TIMEOUT_MS, RELAY_PING_INTERVAL_MS,
} from "../constants.js";
import { createWriteLimiter } from "../writeLimiter.js";
import { newNonce, verifyRelayProof } from "./auth.js";

// The codes a WebSocket may send (RFC 6455, same rule as the ws library): 1005, 1006 and 1015 never go on the wire.
const RESERVED_CLOSE_CODES = new Set([1004, 1005, 1006, 1015]);
const closeCodeFor = (code) => (Number.isInteger(code) && ((code >= 1000 && code <= 1014 && !RESERVED_CLOSE_CODES.has(code)) || (code >= 3000 && code <= 4999)) ? code : 1000);

function reject(socket, status, text) {
  if (socket.destroyed) return;
  socket.write(`HTTP/1.1 ${status} ${text}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
  socket.destroy();
}

// A connection that has not answered the previous ping by the next tick is dead even if TCP does not say so.
function keepAlive(ws, intervalMs) {
  let alive = true;
  ws.on("pong", () => { alive = true; });
  const timer = setInterval(() => {
    if (!alive) return ws.terminate();
    alive = false;
    ws.ping();
  }, intervalMs);
  timer.unref();
  ws.on("close", () => clearInterval(timer));
}

// Copy one direction. Text stays text and binary stays binary; a slow receiver pauses the sender instead of filling memory.
function copyFrames(from, to, onPause) {
  let poll = null;
  from.once("close", () => clearInterval(poll));
  from.on("message", (data, isBinary) => {
    if (to.readyState !== WebSocket.OPEN) return;
    to.send(data, { binary: isBinary }, (err) => { if (err) to.terminate(); });
    if (to.bufferedAmount <= RELAY_HIGH_WATER_BYTES || from.isPaused) return;
    from.pause();
    onPause();
    poll = setInterval(() => {
      if (to.readyState === WebSocket.OPEN && to.bufferedAmount > RELAY_LOW_WATER_BYTES) return;
      clearInterval(poll);
      if (from.readyState === WebSocket.OPEN) from.resume();
    }, RELAY_BACKPRESSURE_POLL_MS);
    poll.unref();
  });
}

function closeWith(ws, code, reason) {
  if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) ws.close(closeCodeFor(code), String(reason || "").slice(0, 100));
}

// close() waits for the peer's close frame, which a paused leg never reads: resume it so the handshake can finish, and cut the
// leg shortly after if the peer stays silent.
function closeThenCut(ws, code, reason) {
  if (ws.isPaused) ws.resume();
  closeWith(ws, code, reason);
  const cut = setTimeout(() => { if (ws.readyState !== WebSocket.CLOSED) ws.terminate(); }, RELAY_LINGER_TERMINATE_MS);
  cut.unref();
}

// `overrides` exists for tests (short timeouts, a small payload limit); production passes none.
export function createRelayHub({ db, trustProxy = false, now = Date.now, overrides = {} } = {}) {
  const cfg = { helloMs: RELAY_HELLO_TIMEOUT_MS, pairMs: RELAY_PAIR_TIMEOUT_MS, maxPayload: RELAY_MAX_PAYLOAD, maxUnauthenticated: RELAY_MAX_UNAUTHENTICATED_CONTROL, maxClientsTotal: RELAY_MAX_CLIENT_LEGS_TOTAL, pingMs: RELAY_PING_INTERVAL_MS, ...overrides };
  // Relayed traffic: big frames, compressed. Control legs are a different server on purpose: tiny frames, no compression, so an
  // unauthenticated socket can neither make the relay decompress a large frame nor share its zlib job limit with relayed traffic.
  const wss = new WebSocketServer({ noServer: true, maxPayload: cfg.maxPayload, perMessageDeflate: RELAY_DEFLATE });
  const controlWss = new WebSocketServer({ noServer: true, maxPayload: RELAY_CONTROL_MAX_PAYLOAD, perMessageDeflate: false });
  const newConnections = createWriteLimiter(RELAY_NEW_CONNECTIONS, now);
  const newControlConnections = createWriteLimiter(RELAY_CONTROL_NEW_CONNECTIONS, now);
  /** @type {Map<string, {ws: WebSocket, pending: Map<string, any>}>} */
  const hosts = new Map();
  const pendingById = new Map();      // id -> { host entry, pending }, so a data leg finds its client without scanning every host
  const legsByHead = new Map();       // paired legs
  const clientsByAddress = new Map(); // waiting plus paired client legs
  let clientsTotal = 0;
  let unauthenticatedControl = 0;
  const stats = { paired: 0, pairTimeouts: 0, hostsAuthenticated: 0, rejected: 0, pauses: 0, earlyDrops: 0 };

  const dropPending = (host, id) => {
    host.pending.delete(id);
    pendingById.delete(id);
  };
  const bump = (map, key, by) => {
    const next = (map.get(key) || 0) + by;
    if (next <= 0) map.delete(key);
    else map.set(key, next);
  };

  function onHostControl(ws) {
    keepAlive(ws, cfg.pingMs);
    const nonce = newNonce();
    ws.send(JSON.stringify({ t: "challenge", nonce }));
    let entry = null;
    let myHead = null;
    let decided = false;
    let counted = true;
    unauthenticatedControl++;
    const uncount = () => { if (counted) { counted = false; unauthenticatedControl--; } };
    const helloTimer = setTimeout(() => closeWith(ws, RELAY_CLOSE.badAuth, "no hello"), cfg.helloMs);
    helloTimer.unref();
    const refuse = (code, why) => { decided = true; clearTimeout(helloTimer); closeWith(ws, code, why); };

    ws.on("message", (data, isBinary) => {
      if (decided || isBinary) return;   // one hello per connection; whatever follows a refusal is not even parsed
      decided = true;
      let hello;
      try { hello = JSON.parse(data.toString("utf8")); } catch { return refuse(RELAY_CLOSE.badAuth, "bad hello"); }
      clearTimeout(helloTimer);
      const head = hello?.head;
      if (hello?.t !== "hello" || typeof head !== "string" || !RELAY_HEAD_PATTERN.test(head)) return refuse(RELAY_CLOSE.badAuth, "bad hello");
      const row = db.raw.prepare("SELECT hostPublicKey FROM sessions WHERE apiKey = ?").get(head);
      if (!row?.hostPublicKey) return refuse(RELAY_CLOSE.noHost, "no registered host key");
      if (!verifyRelayProof(row.hostPublicKey, head, nonce, hello.sig)) return refuse(RELAY_CLOSE.badAuth, "bad signature");

      uncount();
      const old = hosts.get(head);
      entry = { ws, pending: new Map() };
      myHead = head;
      hosts.set(head, entry);
      if (old) {
        for (const p of [...old.pending.values()]) { clearTimeout(p.timer); dropPending(old, p.id); closeThenCut(p.client, RELAY_CLOSE.tryAgain, "host reconnected"); }
        closeWith(old.ws, RELAY_CLOSE.replaced, "replaced by a newer connection");
      }
      stats.hostsAuthenticated++;
      ws.send(JSON.stringify({ t: "ready" }));
    });

    ws.on("close", () => {
      clearTimeout(helloTimer);
      uncount();
      if (!entry || hosts.get(myHead) !== entry) return;   // never attached, or replaced by a newer connection
      hosts.delete(myHead);
      for (const p of [...entry.pending.values()]) { clearTimeout(p.timer); dropPending(entry, p.id); closeThenCut(p.client, RELAY_CLOSE.tryAgain, "host went away"); }
    });
    ws.on("error", () => ws.terminate());
  }

  function onClient(req, socket, head, url, ip) {
    const fromHeader = req.headers[RELAY_HEAD_HEADER];
    const apiHead = (typeof fromHeader === "string" ? fromHeader : null) || url.searchParams.get(RELAY_HEAD_QUERY);
    if (!apiHead || !RELAY_HEAD_PATTERN.test(apiHead)) return reject(socket, 400, "Bad Request");
    if (!newConnections.allow(ip) || (clientsByAddress.get(ip) || 0) >= RELAY_MAX_LEGS_PER_ADDRESS) return reject(socket, 429, "Too Many Requests");
    const host = hosts.get(apiHead);
    if (!host || host.ws.readyState !== WebSocket.OPEN) return reject(socket, 503, "Service Unavailable");
    if (host.pending.size >= RELAY_MAX_PENDING_PER_HEAD || (legsByHead.get(apiHead) || 0) >= RELAY_MAX_LEGS_PER_HEAD || clientsTotal >= cfg.maxClientsTotal) {
      return reject(socket, 503, "Service Unavailable");
    }

    wss.handleUpgrade(req, socket, head, (client) => {
      const id = crypto.randomBytes(16).toString("hex");
      clientsTotal++;
      bump(clientsByAddress, ip, 1);
      client.once("close", () => { clientsTotal--; bump(clientsByAddress, ip, -1); });
      // Until the host has answered, nothing is read from this client: its data stays in the kernel's bounded buffer, not in
      // our memory. Whatever arrived together with the upgrade is queued under a small limit.
      client.pause();
      const early = [];
      let earlyBytes = 0;
      const queueEarly = (data, isBinary) => {
        earlyBytes += data.length;
        if (early.length >= RELAY_EARLY_FRAMES_MAX || earlyBytes > RELAY_EARLY_BYTES_MAX) { stats.earlyDrops++; return client.terminate(); }
        early.push([data, isBinary]);
      };
      client.on("message", queueEarly);
      client.on("error", () => client.terminate());
      const pend = { client, id, early, queueEarly, ip, apiHead, claimed: false };
      pend.timer = setTimeout(() => {
        dropPending(host, id);
        stats.pairTimeouts++;
        closeThenCut(client, RELAY_CLOSE.tryAgain, "host did not answer");
      }, cfg.pairMs);
      pend.timer.unref();
      client.on("close", () => { clearTimeout(pend.timer); dropPending(host, id); });
      keepAlive(client, cfg.pingMs);
      host.pending.set(id, pend);
      pendingById.set(id, { host, pend });
      host.ws.send(JSON.stringify({ t: "open", id, ip }));
    });
  }

  function onData(req, socket, head, url) {
    const id = url.searchParams.get("id") || "";
    const found = /^[0-9a-f]{32}$/.test(id) ? pendingById.get(id) : null;
    const entry = found?.host;
    const pend = found?.pend;
    if (!pend || pend.claimed || pend.client.readyState !== WebSocket.OPEN) return reject(socket, 404, "Not Found");
    // Claimed, not removed: the pair timer keeps running until the upgrade really succeeds, so a broken handshake (ws never
    // calls back for one) cannot orphan the waiting client.
    pend.claimed = true;
    let upgraded = false;
    socket.once("close", () => { if (!upgraded) closeThenCut(pend.client, RELAY_CLOSE.tryAgain, "data leg failed"); });

    wss.handleUpgrade(req, socket, head, (dataLeg) => {
      upgraded = true;
      dropPending(entry, pend.id);
      clearTimeout(pend.timer);
      const { client } = pend;
      keepAlive(dataLeg, cfg.pingMs);
      bump(legsByHead, pend.apiHead, 1);
      stats.paired++;
      client.off("message", pend.queueEarly);
      copyFrames(client, dataLeg, () => stats.pauses++);
      copyFrames(dataLeg, client, () => stats.pauses++);
      for (const [data, isBinary] of pend.early) dataLeg.send(data, { binary: isBinary });
      pend.early.length = 0;
      let done = false;
      const finish = (code, reason) => {
        if (done) return;
        done = true;
        bump(legsByHead, pend.apiHead, -1);
        closeThenCut(client, code, reason);
        closeThenCut(dataLeg, code, reason);
      };
      client.on("close", (code, reason) => finish(code, reason));
      dataLeg.on("close", (code, reason) => finish(code, reason));
      dataLeg.on("error", () => dataLeg.terminate());
      client.resume();
    });
  }

  function onHost(req, socket, head) {
    let ip;
    try {
      ip = clientIpOf(req, trustProxy);
    } catch {
      stats.rejected++;
      return reject(socket, 400, "Bad Request");
    }
    if (!newControlConnections.allow(ip)) return reject(socket, 429, "Too Many Requests");
    if (unauthenticatedControl >= cfg.maxUnauthenticated) return reject(socket, 503, "Service Unavailable");
    controlWss.handleUpgrade(req, socket, head, (ws) => onHostControl(ws));
  }

  return {
    handleUpgrade(req, socket, head) {
      socket.on("error", () => {});
      let url;
      try {
        url = new URL(req.url, "http://relay");
      } catch {
        stats.rejected++;
        return reject(socket, 400, "Bad Request");
      }
      if (url.pathname === RELAY_HOST_PATH) return onHost(req, socket, head);
      if (url.pathname === RELAY_DATA_PATH) return onData(req, socket, head, url);
      if (!RELAY_CLIENT_PATHS.has(url.pathname)) return reject(socket, 404, "Not Found");
      // Only a client leg needs an address for its limits and for the host's cf-connecting-ip; a proxy that sent none is refused.
      let ip;
      try {
        ip = clientIpOf(req, trustProxy);
      } catch {
        stats.rejected++;
        return reject(socket, 400, "Bad Request");
      }
      return onClient(req, socket, head, url, ip);
    },
    /** Cut a host's control leg (a network drop as the host sees it). Its waiting clients are told to retry. */
    dropHost: (apiHead) => hosts.get(apiHead)?.ws.terminate(),
    /** Is a host attached for this HEAD? (what /api/connect asks the signaling room) */
    presence: (apiHead) => hosts.get(apiHead)?.ws.readyState === WebSocket.OPEN,
    stats: () => ({
      ...stats, hosts: hosts.size, clients: clientsTotal, unauthenticatedControl,
      pending: [...hosts.values()].reduce((n, h) => n + h.pending.size, 0),
      legs: [...legsByHead.values()].reduce((n, v) => n + v, 0),
    }),
    close() {
      for (const client of wss.clients) client.terminate();
      for (const ws of controlWss.clients) ws.terminate();
      hosts.clear();
      wss.close();
      controlWss.close();
    },
  };
}
