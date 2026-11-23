// Socket handlers for secure, loopback-only HTTP port forwarding (Stage 3: Port pages).
// Registered only after both admission gates pass (transport/server.js) and wrapped by guardSocketHandlers.

import http from "node:http";
import net from "node:net";
import { loadSettings, saveSettings } from "../../cli/utils/state.js";
import {
  FETCH_TIMEOUT_MS,
  MAX_ALLOWED_PORTS,
  MAX_REQUEST_BODY_BYTES,
  MAX_RESPONSE_BODY_BYTES,
  parseMethod,
  parsePath,
  parseValidPort,
  sanitizeAllowList,
  sanitizeRequestHeaders,
  sanitizeResponseHeaders,
  validateRedirectLocation,
} from "./portForwardPolicy.js";

function ownHostPort() {
  const n = parseInt(process.env.PORT || "2308", 10);
  return Number.isInteger(n) ? n : 2308;
}

function readAllowedPorts(deps) {
  const hostPort = deps.getHostPort();
  const settings = deps.loadSettings() || {};
  return sanitizeAllowList(settings.forwardedPorts, hostPort);
}

function writeAllowedPorts(ports, deps) {
  const hostPort = deps.getHostPort();
  const clean = sanitizeAllowList(ports, hostPort);
  deps.saveSettings({ forwardedPorts: clean });
  return clean;
}

/** Quick TCP loopback probe to show whether an allowed port currently has a listener on 127.0.0.1 or ::1. */
function probePortHost(host, port, timeoutMs = 250) {
  return new Promise((resolve) => {
    const sock = net.createConnection({ host, port });
    let settled = false;
    const done = (ok) => {
      if (settled) return;
      settled = true;
      try { sock.destroy(); } catch {}
      resolve(ok);
    };
    sock.setTimeout(timeoutMs, () => done(false));
    sock.once("connect", () => done(true));
    sock.once("error", () => done(false));
  });
}

async function isPortListening(port) {
  if (await probePortHost("127.0.0.1", port)) return true;
  return probePortHost("::1", port);
}

/** Performs one single-hop loopback HTTP request (never follows redirects, never touches non-loopback hosts). */
function requestLoopback(host, { port, method, path, headers, bodyBuf, timeoutMs }) {
  return new Promise((resolve, reject) => {
    const reqHeaders = {
      ...headers,
      host: `127.0.0.1:${port}`,
      "accept-encoding": "identity",
    };
    if (bodyBuf && bodyBuf.length > 0) {
      reqHeaders["content-length"] = String(bodyBuf.length);
    }

    let settled = false;
    const finish = (err, val) => {
      if (settled) return;
      settled = true;
      if (err) reject(err);
      else resolve(val);
    };

    const req = http.request(
      {
        host,
        port,
        path,
        method,
        headers: reqHeaders,
        timeout: timeoutMs,
      },
      (res) => {
        const status = res.statusCode || 0;
        const statusText = res.statusMessage || "";
        const cleanHeaders = sanitizeResponseHeaders(res.headers);

        // Enforce strict no-off-machine / no-cross-port redirect rule on every 3xx with Location.
        let redirectPath = null;
        if (status >= 300 && status < 400 && cleanHeaders.location) {
          const check = validateRedirectLocation(cleanHeaders.location, port);
          if (!check.ok) {
            res.destroy();
            finish(null, {
              ok: false,
              blocked: true,
              error: check.error,
              status,
            });
            return;
          }
          redirectPath = check.path;
          cleanHeaders.location = check.path;
        }

        const chunks = [];
        let total = 0;
        res.on("data", (chunk) => {
          total += chunk.length;
          if (total > MAX_RESPONSE_BODY_BYTES) {
            res.destroy();
            finish(null, { ok: false, error: `Response too large (max ${MAX_RESPONSE_BODY_BYTES} bytes)` });
            return;
          }
          chunks.push(chunk);
        });
        res.on("end", () => {
          const buf = Buffer.concat(chunks, total);
          finish(null, {
            ok: true,
            status,
            statusText,
            headers: cleanHeaders,
            contentType: cleanHeaders["content-type"] || "application/octet-stream",
            bodyBase64: buf.toString("base64"),
            size: buf.length,
            ...(redirectPath ? { redirectPath } : {}),
          });
        });
        res.on("error", (err) => finish(err));
      }
    );

    req.on("timeout", () => {
      req.destroy(Object.assign(new Error("Request timed out"), { code: "ETIMEDOUT" }));
    });
    req.on("error", (err) => finish(err));
    if (bodyBuf && bodyBuf.length > 0 && method !== "GET" && method !== "HEAD") {
      req.write(bodyBuf);
    }
    req.end();
  });
}

export async function forwardLoopbackHttp(payload, deps) {
  if (!payload || typeof payload !== "object") {
    return { ok: false, error: "Invalid request payload" };
  }
  const hostPort = deps.getHostPort();
  const portCheck = parseValidPort(payload.port, hostPort);
  if (!portCheck.ok) return { ok: false, error: portCheck.error };

  const allowed = readAllowedPorts(deps);
  if (!allowed.includes(portCheck.port)) {
    return { ok: false, error: "Port is not in the allow-list" };
  }

  const methodCheck = parseMethod(payload.method);
  if (!methodCheck.ok) return { ok: false, error: methodCheck.error };

  const pathCheck = parsePath(payload.path);
  if (!pathCheck.ok) return { ok: false, error: pathCheck.error };

  let bodyBuf = null;
  if (payload.bodyBase64 !== undefined && payload.bodyBase64 !== null) {
    if (typeof payload.bodyBase64 !== "string") return { ok: false, error: "Invalid request body" };
    // Fast pre-check on base64 length before decoding.
    if (payload.bodyBase64.length > Math.ceil((MAX_REQUEST_BODY_BYTES * 4) / 3) + 8) {
      return { ok: false, error: "Request body too large" };
    }
    bodyBuf = Buffer.from(payload.bodyBase64, "base64");
    if (bodyBuf.length > MAX_REQUEST_BODY_BYTES) {
      return { ok: false, error: "Request body too large" };
    }
  } else if (typeof payload.body === "string") {
    bodyBuf = Buffer.from(payload.body, "utf8");
    if (bodyBuf.length > MAX_REQUEST_BODY_BYTES) {
      return { ok: false, error: "Request body too large" };
    }
  }

  const headers = sanitizeRequestHeaders(payload.headers);
  const opts = {
    port: portCheck.port,
    method: methodCheck.method,
    path: pathCheck.path,
    headers,
    bodyBuf,
    timeoutMs: deps.timeoutMs ?? FETCH_TIMEOUT_MS,
  };

  try {
    return await requestLoopback("127.0.0.1", opts);
  } catch (err) {
    if (err?.code === "ECONNREFUSED") {
      // Some local dev servers bind IPv6 loopback (::1) only. Retry strictly on ::1.
      try {
        return await requestLoopback("::1", opts);
      } catch (err6) {
        return { ok: false, error: err6?.code === "ECONNREFUSED" ? `Nothing is listening on port ${portCheck.port}` : (err6?.message || "Connection failed") };
      }
    }
    return { ok: false, error: err?.code === "ETIMEDOUT" ? "Local server timed out" : (err?.message || "Request failed") };
  }
}

export function setupPortForwardHandlers(socket, overrides = {}) {
  const deps = {
    loadSettings: overrides.loadSettings || loadSettings,
    saveSettings: overrides.saveSettings || saveSettings,
    getHostPort: overrides.getHostPort || ownHostPort,
    probe: overrides.probe || isPortListening,
    timeoutMs: overrides.timeoutMs ?? FETCH_TIMEOUT_MS,
  };

  socket.on("port:list", async (_payload, callback) => {
    const reply = typeof callback === "function" ? callback : () => {};
    const ports = readAllowedPorts(deps);
    const statuses = await Promise.all(
      ports.map(async (port) => ({ port, listening: await deps.probe(port) }))
    );
    reply({ ok: true, ports, statuses, hostPort: deps.getHostPort() });
  });

  socket.on("port:allow", (payload, callback) => {
    const reply = typeof callback === "function" ? callback : () => {};
    if (!payload || typeof payload !== "object") {
      reply({ ok: false, error: "Invalid payload" });
      return;
    }
    const hostPort = deps.getHostPort();
    const check = parseValidPort(payload.port, hostPort);
    if (!check.ok) {
      reply({ ok: false, error: check.error });
      return;
    }
    const existing = readAllowedPorts(deps);
    if (!existing.includes(check.port) && existing.length >= MAX_ALLOWED_PORTS) {
      reply({ ok: false, error: `At most ${MAX_ALLOWED_PORTS} forwarded ports allowed` });
      return;
    }
    const next = writeAllowedPorts([...existing, check.port], deps);
    reply({ ok: true, port: check.port, ports: next });
  });

  socket.on("port:disallow", (payload, callback) => {
    const reply = typeof callback === "function" ? callback : () => {};
    if (!payload || typeof payload !== "object") {
      reply({ ok: false, error: "Invalid payload" });
      return;
    }
    const hostPort = deps.getHostPort();
    const check = parseValidPort(payload.port, hostPort);
    if (!check.ok) {
      reply({ ok: false, error: check.error });
      return;
    }
    const existing = readAllowedPorts(deps);
    const next = writeAllowedPorts(existing.filter((p) => p !== check.port), deps);
    reply({ ok: true, port: check.port, ports: next });
  });

  socket.on("port:fetch", async (payload, callback) => {
    const reply = typeof callback === "function" ? callback : () => {};
    const result = await forwardLoopbackHttp(payload, deps);
    reply(result);
  });
}
