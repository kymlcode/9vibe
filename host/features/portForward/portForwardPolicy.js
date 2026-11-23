// Pure security and validation rules for loopback-only HTTP port forwarding (Stage 3: Port pages).
// Kept side-effect-free so unit tests can verify every boundary directly.

export const MIN_FORWARD_PORT = 1024;
export const MAX_FORWARD_PORT = 65535;
export const MAX_ALLOWED_PORTS = 32;
export const MAX_PATH_LENGTH = 4096;
export const MAX_REQUEST_BODY_BYTES = 1 * 1024 * 1024;     // 1 MiB
export const MAX_RESPONSE_BODY_BYTES = 4 * 1024 * 1024;    // 4 MiB
export const FETCH_TIMEOUT_MS = 10_000;

export const ALLOWED_METHODS = new Set(["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]);

const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "::1", "[::1]"]);

const BLOCKED_REQUEST_HEADERS = new Set([
  "host",
  "connection",
  "keep-alive",
  "transfer-encoding",
  "upgrade",
  "proxy-authorization",
  "proxy-connection",
  "te",
  "trailer",
  "content-length",
]);

const BLOCKED_RESPONSE_HEADERS = new Set([
  "connection",
  "keep-alive",
  "transfer-encoding",
  "upgrade",
  "proxy-authenticate",
  "proxy-authorization",
  "te",
  "trailer",
  "content-security-policy-report-only",
]);

/** Validates that `raw` is an allowed user-space port number (1024..65535) and NOT the 9Vibe host's own control port. */
export function parseValidPort(raw, hostPort) {
  const num = typeof raw === "number" ? raw : (typeof raw === "string" && /^\d+$/.test(raw.trim()) ? Number(raw.trim()) : NaN);
  if (!Number.isInteger(num) || num < MIN_FORWARD_PORT || num > MAX_FORWARD_PORT) {
    return { ok: false, error: `Port must be an integer between ${MIN_FORWARD_PORT} and ${MAX_FORWARD_PORT}` };
  }
  if (Number.isInteger(hostPort) && num === hostPort) {
    return { ok: false, error: "Host control port cannot be forwarded" };
  }
  return { ok: true, port: num };
}

/** Normalizes a persisted port allow-list array (deduped, sorted, valid, excluding hostPort). */
export function sanitizeAllowList(rawList, hostPort) {
  if (!Array.isArray(rawList)) return [];
  const seen = new Set();
  for (const entry of rawList) {
    const check = parseValidPort(entry, hostPort);
    if (check.ok) seen.add(check.port);
    if (seen.size >= MAX_ALLOWED_PORTS) break;
  }
  return Array.from(seen).sort((a, b) => a - b);
}

/** Validates an HTTP method against the safe allow-list. */
export function parseMethod(raw) {
  if (raw === undefined || raw === null || raw === "") return { ok: true, method: "GET" };
  if (typeof raw !== "string") return { ok: false, error: "Invalid HTTP method" };
  const upper = raw.trim().toUpperCase();
  if (!ALLOWED_METHODS.has(upper)) return { ok: false, error: `Method not allowed: ${upper}` };
  return { ok: true, method: upper };
}

/** Validates a request path: must begin with single `/`, no control chars or protocol-relative `//`. */
export function parsePath(raw) {
  if (raw === undefined || raw === null || raw === "") return { ok: true, path: "/" };
  if (typeof raw !== "string") return { ok: false, error: "Invalid path" };
  if (raw.length > MAX_PATH_LENGTH) return { ok: false, error: "Path too long" };
  if (/[\r\n\0]/.test(raw)) return { ok: false, error: "Path contains control characters" };
  if (!raw.startsWith("/") || raw.startsWith("//") || raw.startsWith("/\\")) {
    return { ok: false, error: "Path must be a relative path starting with /" };
  }
  return { ok: true, path: raw };
}

/** Scrubs outbound request headers before forwarding to 127.0.0.1. */
export function sanitizeRequestHeaders(rawHeaders) {
  const out = {};
  if (!rawHeaders || typeof rawHeaders !== "object" || Array.isArray(rawHeaders)) return out;
  let count = 0;
  for (const [k, v] of Object.entries(rawHeaders)) {
    if (count >= 40) break;
    if (typeof k !== "string" || typeof v !== "string") continue;
    const lower = k.trim().toLowerCase();
    if (!lower || BLOCKED_REQUEST_HEADERS.has(lower) || /[\r\n\0]/.test(lower) || /[\r\n\0]/.test(v)) continue;
    if (v.length > 8192) continue;
    out[lower] = v;
    count++;
  }
  return out;
}

/** Scrubs inbound response headers from the local server. */
export function sanitizeResponseHeaders(rawHeaders) {
  const out = {};
  if (!rawHeaders || typeof rawHeaders !== "object") return out;
  for (const [k, v] of Object.entries(rawHeaders)) {
    const lower = String(k).toLowerCase();
    if (BLOCKED_RESPONSE_HEADERS.has(lower)) continue;
    if (Array.isArray(v)) {
      // Never forward Set-Cookie across untrusted boundaries in raw multi-value form unless clean strings
      out[lower] = v.map(String).join(", ");
    } else if (v !== undefined) {
      out[lower] = String(v);
    }
  }
  return out;
}

/**
 * Inspects a 3xx `Location` header.
 * ONLY permits redirects that stay on loopback (`127.0.0.1` / `localhost` / `[::1]`) AND the EXACT SAME port and `http:` scheme.
 * Any redirect pointing off-machine, to another local port (e.g., host control port), or to a non-http scheme is BLOCKED.
 */
export function validateRedirectLocation(location, expectedPort) {
  if (typeof location !== "string" || !location.trim()) {
    return { ok: false, error: "Empty redirect location" };
  }
  if (/[\r\n\0]/.test(location)) {
    return { ok: false, error: "Invalid redirect location" };
  }
  let parsed;
  try {
    parsed = new URL(location, `http://127.0.0.1:${expectedPort}`);
  } catch {
    return { ok: false, error: "Malformed redirect URL" };
  }
  if (parsed.protocol !== "http:") {
    return { ok: false, error: "Off-machine redirect blocked" };
  }
  const host = parsed.hostname.toLowerCase();
  if (!LOOPBACK_HOSTS.has(host)) {
    return { ok: false, error: "Off-machine redirect blocked" };
  }
  const targetPort = parsed.port ? Number(parsed.port) : 80;
  if (targetPort !== expectedPort) {
    return { ok: false, error: "Cross-port redirect blocked" };
  }
  const normalized = `${parsed.pathname}${parsed.search}${parsed.hash}`;
  const pathCheck = parsePath(normalized);
  if (!pathCheck.ok) return { ok: false, error: "Off-machine redirect blocked" };
  return { ok: true, path: pathCheck.path };
}
