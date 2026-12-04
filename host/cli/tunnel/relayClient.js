// The host's side of the relay (docs/relay-design.md): one authenticated control leg to the backend, and for each client the
// backend announces, a bridge between a data leg to the backend and the host's own Socket.IO on loopback.
import http from "node:http";
import net from "node:net";
import WebSocket from "ws";
import { createLogger } from "../../lib/logger.js";
import {
  RELAY_BACKPRESSURE_POLL_MS, RELAY_BRIDGE_MAX_PAYLOAD, RELAY_BRIDGE_MAX_QUEUED_FRAMES, RELAY_BRIDGE_OPEN_TIMEOUT_MS, RELAY_CLOSE,
  RELAY_CONTROL_MAX_PAYLOAD, RELAY_FALLBACK_ADDRESS, RELAY_HANDSHAKE_TIMEOUT_MS, RELAY_HIGH_WATER_BYTES, RELAY_ID_PATTERN,
  RELAY_KEY_WATCH_MS, RELAY_LOCAL_PATH, RELAY_LOW_WATER_BYTES, RELAY_MAX_BRIDGES, RELAY_PATHS, RELAY_PING_INTERVAL_MS,
  RELAY_RECONNECT, RELAY_ROUTE, RELAY_UPSTREAM_DEFLATE,
} from "./constants.js";

const logger = createLogger("relay");
const RESERVED_CLOSE_CODES = new Set([1004, 1005, 1006, 1015]);
const closeCodeFor = (code) => (Number.isInteger(code) && ((code >= 1000 && code <= 1014 && !RESERVED_CLOSE_CODES.has(code)) || (code >= 3000 && code <= 4999)) ? code : 1000);

// A connection that never opened speaks against the way it took, unless the relay itself answered (it may just be busy).
const isRouteFailure = (opened, error) => !opened && !/server response/i.test(error?.message || "");

function closeWith(ws, code, reason) {
  try {
    if (ws.readyState === WebSocket.OPEN) {
      ws.close(closeCodeFor(code), String(reason || "").slice(0, 100));
    } else if (ws.readyState === WebSocket.CONNECTING) {
      ws.terminate();
    }
  } catch {
    try { ws.terminate(); } catch {}
  }
}

function safeSend(ws, data, opts) {
  if (!ws || ws.readyState !== WebSocket.OPEN) return false;
  try {
    ws.send(data, opts, (err) => { if (err) { try { ws.terminate(); } catch {} } });
    return true;
  } catch {
    try { ws.terminate(); } catch {}
    return false;
  }
}

// One direction of a bridge. Text stays text and binary stays binary. Frames that arrive before the other side is open are
// kept (bounded); a slow receiver pauses the sender instead of filling memory.
function forward(from, to, label, abort) {
  const waiting = [];
  let waitingBytes = 0;
  let poll = null;
  from.once("close", () => clearInterval(poll));
  from.on("message", (data, isBinary) => {
    if (to.readyState === WebSocket.CONNECTING) {
      waitingBytes += data.length;
      if (waiting.length >= RELAY_BRIDGE_MAX_QUEUED_FRAMES || waitingBytes > RELAY_BRIDGE_MAX_PAYLOAD) return abort(`${label}: too much data before the other side opened`);
      waiting.push([data, isBinary]);
      return;
    }
    if (to.readyState !== WebSocket.OPEN) return;
    safeSend(to, data, { binary: isBinary });
    if (to.bufferedAmount <= RELAY_HIGH_WATER_BYTES || from.isPaused) return;
    from.pause();
    poll = setInterval(() => {
      if (to.readyState === WebSocket.OPEN && to.bufferedAmount > RELAY_LOW_WATER_BYTES) return;
      clearInterval(poll);
      if (from.readyState === WebSocket.OPEN) from.resume();
    }, RELAY_BACKPRESSURE_POLL_MS);
    poll.unref();
  });
  to.on("open", () => {
    for (const [data, isBinary] of waiting) {
      if (!safeSend(to, data, { binary: isBinary })) break;
    }
    waiting.length = 0;
  });
}

/**
 * @param {object} o
 * @param {string} o.relayUrl ws:// or wss:// origin of the backend
 * @param {number} o.localPort the host's own server
 * @param {() => string|null} o.getHead the key HEAD (asked on every attempt: the key can change)
 * @param {(head: string, nonce: string) => string} o.sign Ed25519 proof over the relay challenge
 * @param {{ready: Promise<void>, dial: () => {options: object, failed: () => void}}} [o.route] which way to dial (relayRoute.js); the system's without one
 * @param {object} [o.timing] tests only: overrides of RELAY_RECONNECT
 * @param {object} [o.controlHeaders] tests only: extra headers on the control leg (a reverse proxy sets x-real-ip in production)
 */
export function createRelayClient({ relayUrl, localPort, getHead, sign, route = null, timing = {}, controlHeaders = {} }) {
  const reconnect = { ...RELAY_RECONNECT, ...timing };
  const bridges = new Set();
  let control = null;
  let retryTimer = null;
  let pingTimer = null;
  let firstConnect = null;
  let keyChanged = false;      // we cut the control leg ourselves
  let stopped = false;
  let up = false;
  let connectedHead = null;
  let attempt = 0;
  let lastError = "";
  const readyWaiters = new Set();

  const setUp = (value) => {
    up = value;
    if (!value) return;
    for (const w of readyWaiters) w.resolve();
    readyWaiters.clear();
  };

  function scheduleReconnect(afterCode) {
    if (stopped || retryTimer) return;
    const base = afterCode === RELAY_CLOSE.replaced ? reconnect.replacedMs : Math.min(reconnect.maxMs, reconnect.baseMs * 2 ** Math.min(attempt, 10));
    const delay = base * (1 - reconnect.jitter * Math.random());
    attempt++;
    if (afterCode === RELAY_CLOSE.replaced) logger.warn("another host process is using this key; waiting before taking the relay back");
    // Not unref'd: a host that is only waiting for the relay must not exit while it waits.
    retryTimer = setTimeout(() => { retryTimer = null; connect(); }, delay);
  }

  const pingIntervalMs = reconnect.pingIntervalMs ?? RELAY_PING_INTERVAL_MS;
  const handshakeTimeoutMs = reconnect.handshakeTimeoutMs ?? RELAY_HANDSHAKE_TIMEOUT_MS;

  function connect() {
    if (stopped) return;
    clearInterval(pingTimer);
    pingTimer = null;
    const head = getHead();
    if (!head) {
      lastError = "no key yet";
      return scheduleReconnect();
    }
    connectedHead = head;
    const way = route?.dial();
    const ws = new WebSocket(`${relayUrl}${RELAY_PATHS.control}`, { perMessageDeflate: false, handshakeTimeout: handshakeTimeoutMs, maxPayload: RELAY_CONTROL_MAX_PAYLOAD, headers: controlHeaders, ...way?.options });
    let opened = false;
    keyChanged = false;
    control = ws;
    let alive = true;
    let myPingTimer = null;
    // Guard against half-open upgrades that survive macOS sleep/wake without firing ws's own handshakeTimeout.
    const handshakeGuard = setTimeout(() => {
      if (control !== ws || stopped || ws.readyState !== WebSocket.CONNECTING) return;
      lastError = "handshake stalled";
      logger.warn("relay control handshake stalled; reconnecting");
      try { ws.terminate(); } catch {}
    }, handshakeTimeoutMs + 2000);
    handshakeGuard.unref?.();

    const clearSocketTimers = () => {
      clearTimeout(handshakeGuard);
      if (myPingTimer) {
        clearInterval(myPingTimer);
        if (pingTimer === myPingTimer) pingTimer = null;
        myPingTimer = null;
      }
    };

    ws.on("open", () => {
      opened = true;
      clearTimeout(handshakeGuard);
      if (control !== ws || stopped) return;
      alive = true;
      myPingTimer = setInterval(() => {
        if (control !== ws || stopped) { clearSocketTimers(); return; }
        if (ws.readyState !== WebSocket.OPEN) {
          if (ws.readyState !== WebSocket.CONNECTING) {
            clearSocketTimers();
            try { ws.terminate(); } catch {}
          }
          return;
        }
        if (!alive) {
          clearSocketTimers();
          try { ws.terminate(); } catch {}
          return;
        }
        alive = false;
        try { ws.ping(); } catch { clearSocketTimers(); try { ws.terminate(); } catch {} }
      }, pingIntervalMs);
      myPingTimer.unref?.();
      pingTimer = myPingTimer;
    });
    ws.on("pong", () => { alive = true; });
    ws.on("message", (raw, isBinary) => {
      if (isBinary) return;
      alive = true;
      let msg;
      try { msg = JSON.parse(raw.toString("utf8")); } catch { return; }
      if (msg.t === "challenge" && typeof msg.nonce === "string") {
        safeSend(ws, JSON.stringify({ t: "hello", head, sig: sign(head, msg.nonce) }));
      } else if (msg.t === "ready") {
        attempt = 0;
        lastError = "";
        setUp(true);
        logger.info("relay control leg is up");
      } else if (msg.t === "open") {
        openBridge(msg);
      } else if (msg.t === "cloudMint") {
        forwardCloudMint(ws, msg);
      }
    });
    ws.on("error", (e) => {
      lastError = e.message;
      if (isRouteFailure(opened, e) && !stopped && !keyChanged) way?.failed();
      clearSocketTimers();
    });
    ws.on("close", (code, reason) => {
      clearSocketTimers();
      if (control === ws) control = null;
      setUp(false);
      if (code !== 1000) lastError = lastError || `closed ${code} ${reason.toString()}`.trim();
      if (!stopped) logger.warn(`relay control leg closed (${code}); retrying`);
      scheduleReconnect(code);
    });
  }

  function openBridge({ id, ip }) {
    if (typeof id !== "string" || !RELAY_ID_PATTERN.test(id)) return;
    if (bridges.size >= RELAY_MAX_BRIDGES) return logger.warn("too many relayed connections; ignoring an open request");
    // cf-connecting-ip is how this host tells a remote socket from its own UI (isTunnel in transport/server.js): it must always be there.
    const address = typeof ip === "string" && net.isIP(ip) ? ip : RELAY_FALLBACK_ADDRESS;
    const way = route?.dial();
    const upstream = new WebSocket(`${relayUrl}${RELAY_PATHS.data}?id=${id}`, { perMessageDeflate: RELAY_UPSTREAM_DEFLATE, maxPayload: RELAY_BRIDGE_MAX_PAYLOAD, ...way?.options });
    let upstreamOpened = false;
    const local = new WebSocket(`ws://127.0.0.1:${localPort}${RELAY_LOCAL_PATH}`, {
      headers: { "cf-connecting-ip": address, "x-forwarded-for": address },
      perMessageDeflate: false,
      maxPayload: RELAY_BRIDGE_MAX_PAYLOAD,
    });
    const bridge = { upstream, local };
    bridges.add(bridge);
    let done = false;
    const finish = (code, reason) => {
      if (done) return;
      done = true;
      clearTimeout(openTimer);
      bridges.delete(bridge);
      closeWith(upstream, code, reason);
      closeWith(local, code, reason);
    };
    const abort = (why) => {
      logger.debug(`bridge aborted: ${why}`);
      upstream.terminate();
      local.terminate();
      finish(1011, why);
    };
    const openTimer = setTimeout(() => {
      if (!upstreamOpened) way?.failed();      // silence: no error will say so
      abort("a leg did not open in time");
    }, reconnect.bridgeOpenTimeoutMs ?? RELAY_BRIDGE_OPEN_TIMEOUT_MS);
    openTimer.unref?.();
    forward(upstream, local, "client to host", abort);
    forward(local, upstream, "host to client", abort);
    upstream.on("open", () => { upstreamOpened = true; if (local.readyState === WebSocket.OPEN) clearTimeout(openTimer); });
    local.on("open", () => { if (upstream.readyState === WebSocket.OPEN) clearTimeout(openTimer); });
    upstream.on("close", (code, reason) => { if (!done && !stopped) logger.debug(`bridge: relay leg closed first (${code} ${reason.toString().replace(/\s+/g, " ")})`); finish(code, reason.toString()); });
    local.on("close", (code, reason) => { if (!done && !stopped) logger.debug(`bridge: local leg closed first (${code} ${reason.toString().replace(/\s+/g, " ")})`); finish(code, reason.toString()); });
    upstream.on("error", (e) => {
      if (isRouteFailure(upstreamOpened, e) && !done && !stopped) way?.failed();
      upstream.terminate();
    });
    local.on("error", () => local.terminate());
  }

  function forwardCloudMint(ws, { reqId, proof }) {
    if (typeof reqId !== "string" || !/^[0-9a-f]{16,64}$/.test(reqId)) return;
    const reply = (status, body, error = null) => {
      if (control !== ws || stopped) return;
      safeSend(ws, JSON.stringify({
        t: "cloudMintResult",
        reqId,
        status,
        ...(body && typeof body === "object" ? { body } : {}),
        ...(error ? { error } : {}),
      }));
    };
    if (typeof proof !== "string" || !proof || proof.length > 4096) {
      return reply(400, { error: "Invalid cloudMint proof", code: "invalid_proof" });
    }
    const payload = Buffer.from(JSON.stringify({ proof }), "utf8");
    const req = http.request({
      hostname: "127.0.0.1",
      port: localPort,
      path: "/api/cloud/mint",
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "Content-Length": String(payload.length),
      },
      timeout: 8500,
    }, (res) => {
      const chunks = [];
      let bytes = 0;
      res.on("data", (chunk) => {
        bytes += chunk.length;
        if (bytes <= 8192) chunks.push(chunk);
      });
      res.on("end", () => {
        let parsed = null;
        try { parsed = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch {}
        reply(res.statusCode || 500, parsed, parsed?.error || null);
      });
    });
    req.on("timeout", () => {
      req.destroy(new Error("local cloud mint timed out"));
    });
    req.on("error", (err) => {
      logger.warn(`cloudMint local forward failed: ${err?.message || err}`);
      reply(503, { error: "Local host server unavailable", code: "host_local_unavailable" }, "Local host server unavailable");
    });
    req.end(payload);
  }

  // Follow the key AND detect OS sleep/wake clock jumps:
  // 1) A regenerated key has a new HEAD → cut old leg and sign for the new one.
  // 2) After macOS DarkWake/sleep, half-open TCP sockets hang silently until ping timeout + backoff.
  //    Detecting a wall-clock jump lets us probe/reconnect within seconds instead of waiting 50s+.
  const keyWatchMs = reconnect.keyWatchMs ?? RELAY_KEY_WATCH_MS;
  let lastWatchAt = Date.now();
  let wakeProbeTimer = null;
  const keyWatch = setInterval(() => {
    const nowMs = Date.now();
    const gap = nowMs - lastWatchAt;
    lastWatchAt = nowMs;
    if (gap > Math.max(15_000, keyWatchMs * 3) && !stopped) {
      logger.info(`clock jump detected (${Math.round(gap / 1000)}s, likely woke from sleep); verifying relay leg`);
      attempt = 0;
      if (retryTimer) {
        clearTimeout(retryTimer);
        retryTimer = null;
        connect();
        return;
      }
      if (control && control.readyState === WebSocket.OPEN) {
        const ws = control;
        let answered = false;
        const onWakePong = () => { answered = true; };
        ws.once("pong", onWakePong);
        try { ws.ping(); } catch { ws.terminate(); return; }
        clearTimeout(wakeProbeTimer);
        wakeProbeTimer = setTimeout(() => {
          ws.off("pong", onWakePong);
          if (!answered && control === ws && !stopped) {
            logger.warn("relay leg unresponsive after wake; reconnecting immediately");
            ws.terminate();
          }
        }, 3000);
        wakeProbeTimer.unref?.();
        return;
      }
    }
    const now = getHead();
    if (!now || !control || now === connectedHead) return;
    logger.info("the key changed; re-registering the relay under the new key");
    keyChanged = true;
    control.terminate();
  }, keyWatchMs);
  keyWatch.unref?.();

  if (route) {
    // The first connection should already take the better way; a comparison that takes long is not waited for.
    firstConnect = setTimeout(begin, RELAY_ROUTE.firstWaitMs);
    route.ready.then(begin);
    function begin() {
      clearTimeout(firstConnect);
      if (!control && !retryTimer) connect();
    }
  } else {
    connect();
  }

  return {
    isUp: () => up,
    state: () => ({ up, attempt, lastError, bridges: bridges.size }),
    /** Resolves when the control leg is authenticated; rejects after `timeoutMs` (with the last error) or when stopped. */
    waitReady(timeoutMs) {
      if (up) return Promise.resolve();
      return new Promise((resolve, reject) => {
        const waiter = { resolve: () => { clearTimeout(timer); resolve(); }, reject };
        // Not unref'd: the rejection must still happen when nothing else keeps the process alive.
        const timer = setTimeout(() => { readyWaiters.delete(waiter); reject(new Error(`relay not reachable: ${lastError || "no answer"}`)); }, timeoutMs);
        readyWaiters.add(waiter);
      });
    },
    stop() {
      if (stopped) return;
      stopped = true;
      up = false;
      clearTimeout(retryTimer);
      clearTimeout(firstConnect);
      clearTimeout(wakeProbeTimer);
      clearInterval(pingTimer);
      clearInterval(keyWatch);
      for (const w of readyWaiters) w.reject(new Error("relay stopped"));
      readyWaiters.clear();
      if (control) control.terminate();
      for (const b of bridges) { b.upstream.terminate(); b.local.terminate(); }
      bridges.clear();
    },
  };
}
