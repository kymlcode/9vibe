// The relay hub (docs/relay-design.md): pairs a client's WebSocket with a data leg that the host opens on request, and copies
// frames between them without looking inside. One process, state in memory.
import crypto from "node:crypto";
import { WebSocket, WebSocketServer } from "ws";
import { clientIpOf } from "../clientIp.js";
import {
  RELAY_BACKPRESSURE_POLL_MS, RELAY_CLIENT_PATHS, RELAY_CLOSE, RELAY_DATA_PATH, RELAY_DEFLATE, RELAY_EARLY_FRAMES_MAX,
  RELAY_HEAD_HEADER, RELAY_HEAD_PATTERN, RELAY_HEAD_QUERY, RELAY_HELLO_TIMEOUT_MS, RELAY_HIGH_WATER_BYTES, RELAY_HOST_PATH,
  RELAY_LOW_WATER_BYTES, RELAY_MAX_LEGS_PER_ADDRESS, RELAY_MAX_LEGS_PER_HEAD, RELAY_MAX_PAYLOAD, RELAY_MAX_PENDING_PER_HEAD,
  RELAY_NEW_CONNECTIONS, RELAY_PAIR_TIMEOUT_MS, RELAY_PING_INTERVAL_MS, RELAY_PONG_TIMEOUT_MS,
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

// A connection that stops answering pings is dead even if TCP does not say so.
function keepAlive(ws) {
  let alive = true;
  ws.on("pong", () => { alive = true; });
  const timer = setInterval(() => {
    if (!alive) return ws.terminate();
    alive = false;
    ws.ping();
  }, RELAY_PING_INTERVAL_MS + RELAY_PONG_TIMEOUT_MS);
  timer.unref();
  ws.on("close", () => clearInterval(timer));
}

// Copy one direction. Text stays text and binary stays binary; a slow receiver pauses the sender instead of filling memory.
function copyFrames(from, to, onPause) {
  from.on("message", (data, isBinary) => {
    if (to.readyState !== WebSocket.OPEN) return;
    to.send(data, { binary: isBinary }, (err) => { if (err) to.terminate(); });
    if (to.bufferedAmount <= RELAY_HIGH_WATER_BYTES || from.isPaused) return;
    from.pause();
    onPause();
    const poll = setInterval(() => {
      if (to.readyState === WebSocket.OPEN && to.bufferedAmount > RELAY_LOW_WATER_BYTES) return;
      clearInterval(poll);
      if (from.readyState === WebSocket.OPEN) from.resume();
    }, RELAY_BACKPRESSURE_POLL_MS);
    poll.unref();
    from.once("close", () => clearInterval(poll));
  });
}

function closeWith(ws, code, reason) {
  if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) ws.close(closeCodeFor(code), String(reason || "").slice(0, 100));
}

// `overrides` exists for tests (short timeouts, a small payload limit); production passes none.
export function createRelayHub({ db, trustProxy = false, now = Date.now, overrides = {} } = {}) {
  const cfg = { helloMs: RELAY_HELLO_TIMEOUT_MS, pairMs: RELAY_PAIR_TIMEOUT_MS, maxPayload: RELAY_MAX_PAYLOAD, ...overrides };
  const wss = new WebSocketServer({ noServer: true, maxPayload: cfg.maxPayload, perMessageDeflate: RELAY_DEFLATE });
  const newConnections = createWriteLimiter(RELAY_NEW_CONNECTIONS, now);
  /** @type {Map<string, {ws: WebSocket, pending: Map<string, any>}>} */
  const hosts = new Map();
  const legsByHead = new Map();
  const legsByAddress = new Map();
  const stats = { paired: 0, pairTimeouts: 0, hostsAuthenticated: 0, rejected: 0, pauses: 0 };

  const bump = (map, key, by) => {
    const next = (map.get(key) || 0) + by;
    if (next <= 0) map.delete(key);
    else map.set(key, next);
  };

  function onHostControl(ws) {
    keepAlive(ws);
    const nonce = newNonce();
    ws.send(JSON.stringify({ t: "challenge", nonce }));
    let entry = null;
    let myHead = null;
    const helloTimer = setTimeout(() => closeWith(ws, RELAY_CLOSE.badAuth, "no hello"), cfg.helloMs);
    helloTimer.unref();

    ws.on("message", (data, isBinary) => {
      if (entry || isBinary) return;
      let hello;
      try { hello = JSON.parse(data.toString("utf8")); } catch { return closeWith(ws, RELAY_CLOSE.badAuth, "bad hello"); }
      clearTimeout(helloTimer);
      const head = hello?.head;
      if (hello?.t !== "hello" || typeof head !== "string" || !RELAY_HEAD_PATTERN.test(head)) return closeWith(ws, RELAY_CLOSE.badAuth, "bad hello");
      const row = db.raw.prepare("SELECT hostPublicKey FROM sessions WHERE apiKey = ?").get(head);
      if (!row?.hostPublicKey) return closeWith(ws, RELAY_CLOSE.noHost, "no registered host key");
      if (!verifyRelayProof(row.hostPublicKey, head, nonce, hello.sig)) return closeWith(ws, RELAY_CLOSE.badAuth, "bad signature");

      const old = hosts.get(head);
      entry = { ws, pending: new Map() };
      myHead = head;
      hosts.set(head, entry);
      if (old) {
        for (const p of old.pending.values()) { clearTimeout(p.timer); closeWith(p.client, RELAY_CLOSE.tryAgain, "host reconnected"); }
        closeWith(old.ws, RELAY_CLOSE.replaced, "replaced by a newer connection");
      }
      stats.hostsAuthenticated++;
      ws.send(JSON.stringify({ t: "ready" }));
    });

    ws.on("close", () => {
      clearTimeout(helloTimer);
      if (!entry || hosts.get(myHead) !== entry) return;   // never attached, or replaced by a newer connection
      hosts.delete(myHead);
      for (const p of entry.pending.values()) { clearTimeout(p.timer); closeWith(p.client, RELAY_CLOSE.tryAgain, "host went away"); }
    });
    ws.on("error", () => ws.terminate());
  }

  function onClient(req, socket, head, url, ip) {
    const fromHeader = req.headers[RELAY_HEAD_HEADER];
    const apiHead = (typeof fromHeader === "string" ? fromHeader : null) || url.searchParams.get(RELAY_HEAD_QUERY);
    if (!apiHead || !RELAY_HEAD_PATTERN.test(apiHead)) return reject(socket, 400, "Bad Request");
    if (!newConnections.allow(ip) || (legsByAddress.get(ip) || 0) >= RELAY_MAX_LEGS_PER_ADDRESS) return reject(socket, 429, "Too Many Requests");
    const host = hosts.get(apiHead);
    if (!host || host.ws.readyState !== WebSocket.OPEN) return reject(socket, 503, "Service Unavailable");
    if (host.pending.size >= RELAY_MAX_PENDING_PER_HEAD || (legsByHead.get(apiHead) || 0) >= RELAY_MAX_LEGS_PER_HEAD) return reject(socket, 503, "Service Unavailable");

    wss.handleUpgrade(req, socket, head, (client) => {
      const id = crypto.randomBytes(16).toString("hex");
      const early = [];
      let earlyBytes = 0;
      const queueEarly = (data, isBinary) => {
        earlyBytes += data.length;
        if (early.length >= RELAY_EARLY_FRAMES_MAX || earlyBytes > cfg.maxPayload) return client.terminate();
        early.push([data, isBinary]);
      };
      client.on("message", queueEarly);
      client.on("error", () => client.terminate());
      const pend = { client, id, early, queueEarly, ip, apiHead };
      pend.timer = setTimeout(() => {
        host.pending.delete(id);
        stats.pairTimeouts++;
        closeWith(client, RELAY_CLOSE.tryAgain, "host did not answer");
      }, cfg.pairMs);
      pend.timer.unref();
      client.on("close", () => { clearTimeout(pend.timer); host.pending.delete(id); });
      keepAlive(client);
      host.pending.set(id, pend);
      host.ws.send(JSON.stringify({ t: "open", id, ip }));
    });
  }

  function onData(req, socket, head, url) {
    const id = url.searchParams.get("id") || "";
    const entry = /^[0-9a-f]{32}$/.test(id) ? [...hosts.values()].find((h) => h.pending.has(id)) : null;
    const pend = entry?.pending.get(id);
    if (!pend || pend.client.readyState !== WebSocket.OPEN) return reject(socket, 404, "Not Found");
    entry.pending.delete(id);
    clearTimeout(pend.timer);

    wss.handleUpgrade(req, socket, head, (dataLeg) => {
      const { client, ip } = pend;
      keepAlive(dataLeg);
      bump(legsByHead, pend.apiHead, 1);
      bump(legsByAddress, ip, 1);
      stats.paired++;
      client.off("message", pend.queueEarly);
      copyFrames(client, dataLeg, () => stats.pauses++);
      copyFrames(dataLeg, client, () => stats.pauses++);
      for (const [data, isBinary] of pend.early) dataLeg.send(data, { binary: isBinary });
      let done = false;
      const finish = (code, reason) => {
        if (done) return;
        done = true;
        bump(legsByHead, pend.apiHead, -1);
        bump(legsByAddress, ip, -1);
        closeWith(client, code, reason);
        closeWith(dataLeg, code, reason);
      };
      client.on("close", (code, reason) => finish(code, reason));
      dataLeg.on("close", (code, reason) => finish(code, reason));
      dataLeg.on("error", () => dataLeg.terminate());
    });
  }

  return {
    /** Returns false for a path the relay does not serve, so the caller can answer 404. */
    handleUpgrade(req, socket, head) {
      socket.on("error", () => {});
      let url;
      try {
        url = new URL(req.url, "http://relay");
      } catch {
        stats.rejected++;
        return reject(socket, 400, "Bad Request");
      }
      if (url.pathname === RELAY_HOST_PATH) return wss.handleUpgrade(req, socket, head, (ws) => onHostControl(ws));
      if (url.pathname === RELAY_DATA_PATH) return onData(req, socket, head, url);
      if (!RELAY_CLIENT_PATHS.has(url.pathname)) return reject(socket, 404, "Not Found");
      // Only a client leg needs an address (limits and the host's cf-connecting-ip); a proxy that sent none is refused.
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
    stats: () => ({ ...stats, hosts: hosts.size, pending: [...hosts.values()].reduce((n, h) => n + h.pending.size, 0), legs: [...legsByHead.values()].reduce((n, v) => n + v, 0) }),
    close() {
      for (const client of wss.clients) client.terminate();
      hosts.clear();
      wss.close();
    },
  };
}
