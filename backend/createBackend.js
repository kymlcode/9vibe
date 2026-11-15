// Self-hosted backend: the unmodified web/app/api routes in plain Node on SQLite (not mounted: docs/backend-selfhost.md).
import http from "node:http";
import path from "node:path";
import { registerHooks } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";
import { contextStorage } from "./cloudflareContext.js";
import net from "node:net";
import {
  CONNECTIONS_CHECK_INTERVAL_MS, DEFAULT_BIND_HOST, HEADERS_TIMEOUT_MS, KEEP_ALIVE_TIMEOUT_MS, LIMITED_WRITE_ROUTES, LOOPBACK_ADDRESSES,
  MAX_BODY_BYTES, MAX_TEMP_KEY_MINUTES, PROXY_IP_HEADER, REQUEST_TIMEOUT_MS, ROUTE_ENV_KEYS, ROUTE_FILES, ROUTE_IP_HEADER, SHUTDOWN_GRACE_MS,
} from "./constants.js";
import { openDatabase } from "./d1Sqlite.js";
import { resolve } from "./loaderHooks.js";
import { migrate } from "./migrate.js";
import { createWriteLimiter } from "./writeLimiter.js";

const HERE = path.dirname(fileURLToPath(import.meta.url));
registerHooks({ resolve });

const ROUTES_DIR = path.join(HERE, "..", "web", "app", "api");
const loadRoute = (name) => import(pathToFileURL(path.join(ROUTES_DIR, name, "route.js")).href);

// Presence probe used by /api/connect. There is no signaling room yet, so no agent is ever "on the relay".
const noSignalingDo = {
  idFromName: (name) => name,
  get: () => ({ fetch: async () => Response.json({ agentPresent: false }) }),
};

async function readBody(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) throw Object.assign(new Error("body too large"), { status: 413 });
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

// The client IP the routes rate-limit on. A client-sent cf-connecting-ip is never believed. With trustProxy, x-real-ip is
// believed only from a loopback peer (the proxy on this machine) and only if it is an IP; a loopback peer without a valid
// one is a proxy misconfiguration (all clients would share one bucket), so it is refused.
export function clientIpOf(req, trustProxy) {
  const peer = req.socket.remoteAddress || "unknown";
  if (!trustProxy || !LOOPBACK_ADDRESSES.has(peer)) return peer;
  const proxied = req.headers[PROXY_IP_HEADER];
  if (typeof proxied !== "string" || !net.isIP(proxied)) throw Object.assign(new Error("proxy did not set a valid x-real-ip"), { status: 400 });
  return proxied;
}

/**
 * @param {object} o
 * @param {string} o.dbFile SQLite file path, or ":memory:"
 * @param {boolean} [o.trustProxy] read the client IP from x-real-ip (set it only behind a proxy that overwrites that header)
 * @param {object} [o.env] values for ROUTE_ENV_KEYS (APP_SECRET, BUILD_VERSION, ...)
 */
export function createBackend({ dbFile, trustProxy = false, env = {} }) {
  const db = openDatabase(dbFile);
  migrate(db);
  const writeLimiter = createWriteLimiter();
  const routeEnv = { DB: db, SIGNALING_DO: noSignalingDo };
  for (const key of ROUTE_ENV_KEYS) if (env[key] !== undefined) routeEnv[key] = env[key];

  async function handle(req, res) {
    const url = new URL(req.url, "http://backend");
    if (req.method === "GET" && url.pathname === "/api/health") {
      res.writeHead(200, { "Content-Type": "application/json" });
      return res.end(JSON.stringify({ status: "ok" }));
    }
    const routeName = ROUTE_FILES[url.pathname];
    if (!routeName) return sendError(res, 404, "Not found");
    const handler = (await loadRoute(routeName))[req.method];
    if (!handler) return sendError(res, 405, "Method not allowed");

    const headers = new Headers();
    for (const [k, v] of Object.entries(req.headers)) if (v !== undefined) headers.set(k, Array.isArray(v) ? v.join(", ") : v);
    const ip = clientIpOf(req, trustProxy);
    headers.set(ROUTE_IP_HEADER, ip);
    const routeKey = `${req.method} ${url.pathname}`;
    if (LIMITED_WRITE_ROUTES.has(routeKey) && !writeLimiter.allow(ip)) {
      res.writeHead(429, { "Content-Type": "application/json", "Retry-After": "60" });
      return res.end(JSON.stringify({ error: "Too many requests. Try again shortly." }));
    }
    const hasBody = req.method !== "GET" && req.method !== "HEAD";
    const payload = hasBody ? await readBody(req) : undefined;
    if (routeKey === "POST /api/temp-key/create" && !validExpiry(payload)) return sendError(res, 400, "Invalid expiryMinutes");
    const request = new Request(url, { method: req.method, headers, body: payload });

    const response = await contextStorage.run({ env: routeEnv }, () => handler(request));
    res.writeHead(response.status, Object.fromEntries(response.headers));
    res.end(Buffer.from(await response.arrayBuffer()));
  }

  const server = http.createServer({
    headersTimeout: HEADERS_TIMEOUT_MS, requestTimeout: REQUEST_TIMEOUT_MS, keepAliveTimeout: KEEP_ALIVE_TIMEOUT_MS,
    connectionsCheckingInterval: CONNECTIONS_CHECK_INTERVAL_MS,
  }, (req, res) => {
    handle(req, res).catch((e) => {
      if (!e.status) console.error(`[backend] ${req.method} ${req.url?.slice(0, 100)}: ${e.message}`);
      sendError(res, e.status || 500, e.status ? e.message : "Internal error");
    });
  });
  let closing = null;

  return {
    db,
    server,
    listen: (port = 0, host = DEFAULT_BIND_HOST) => new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen(port, host, () => {
        server.off("error", reject);
        resolve(server.address().port);
      });
    }),
    // Idempotent; drops connections still open after a grace period so one slow client cannot hold shutdown.
    close: () => (closing ??= new Promise((resolve) => {
      const timer = setTimeout(() => server.closeAllConnections(), SHUTDOWN_GRACE_MS);
      server.close(() => { clearTimeout(timer); db.close(); resolve(); });
      server.closeIdleConnections();
    })),
  };
}

// The route stores whatever number it is given: an absurd one never expires, and a huge one cannot even be read back.
function validExpiry(payload) {
  let body;
  try {
    body = JSON.parse(payload.toString("utf8"));
  } catch {
    return true; // not JSON: the route answers it
  }
  const minutes = body?.expiryMinutes;
  return minutes === undefined || (Number.isFinite(minutes) && minutes >= 1 && minutes <= MAX_TEMP_KEY_MINUTES);
}

function sendError(res, status, message) {
  if (res.headersSent) return res.destroy();
  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify({ error: message }));
}
