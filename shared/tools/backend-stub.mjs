// Local stand-in for the pairing backend (the Cloudflare Worker + D1 in web/app/api). For tests and development only.
//
// What it is: the same routes, status codes, JSON shapes, validation, signature checks and host-key replacement rules as
// the real routes. The pure parts are IMPORTED from web/shared/utils (apiKey, sessionMutationAuth, apiResponse) rather than
// copied, so a change there is a change here. Only storage differs: two in-memory maps instead of D1 tables.
//
// What it is not: no signaling relay (WebSocket rooms), no TURN, no admin, OTA or IAP, no rate limiting beyond a plain
// failure counter, no persistence. Do not point real users at it.
//
// Routes (web/app/api/**/route.js and web/hotRoutes.js are the sources):
//   POST   /api/session/create       POST /api/session/update   POST /api/session/heartbeat   DELETE /api/session/delete
//   POST   /api/temp-key/create      GET  /api/temp-key/verify  DELETE /api/temp-key/remove
//   POST   /api/connect              GET  /api/webrtc/turn-credentials     GET /api/health (not in the real backend)
import http from "node:http";
import { canReplaceHostKey, checkMutationAuth } from "../../web/shared/utils/sessionMutationAuth.js";
import { isAcceptedApiKey, normalizeApiKey, parseApiKey } from "../../web/shared/utils/apiKey.js";
import { corsHeaders } from "../../web/shared/utils/apiResponse.js";

const TEMP_KEY_CHARS = "ABCDEFGHIJKLMNPQRSTUVWXYZ123456789";      // web/app/api/temp-key/create/route.js
const TEMP_KEY_LENGTH = 6;
const TEMP_KEY_PATTERN = /^[A-NP-Z1-9]{6}$/;                    // web/app/api/temp-key/verify/route.js
const TEMP_KEY_DEFAULT_MINUTES = 30;
const OFFLINE_GRACE_SEC = 300;
const VERIFY_FAIL_LIMIT = 40;                                   // RATE_LIMITS.tempKeyVerify
const CONNECT_FAIL_LIMIT = 60;                                  // RATE_LIMITS.connect
const WINDOW_MS = 60_000;

export function createBackendStub({ now = () => Date.now(), tokenSecretOk = true } = {}) {
  /** @type {Map<string, any>} apiKey(HEAD) -> sessions row */
  const sessions = new Map();
  /** @type {Map<string, {api_key:string, expires_at:number, created_at:number}>} */
  const tempKeys = new Map();
  const failures = new Map();                                     // `${scope}:${ip}` -> [timestamps]
  const log = [];                                                 // every request, for assertions

  const json = (res, status, body, extra = {}) => {
    res.writeHead(status, { "Content-Type": "application/json", ...corsHeaders, ...extra });
    res.end(JSON.stringify(body));
  };
  const ok = (res, data) => json(res, 200, data);
  const err = (res, message, status = 400) => json(res, status, { error: message });

  const recordFailure = (scope, ip) => {
    const k = `${scope}:${ip}`;
    const arr = (failures.get(k) || []).filter((t) => now() - t < WINDOW_MS);
    arr.push(now());
    failures.set(k, arr);
  };
  const limited = (scope, ip, limit) => (failures.get(`${scope}:${ip}`) || []).filter((t) => now() - t < WINDOW_MS).length >= limit;

  async function body(req) {
    const chunks = [];
    for await (const c of req) { chunks.push(c); if (chunks.reduce((n, b) => n + b.length, 0) > 1_000_000) throw new Error("body too large"); }
    const text = Buffer.concat(chunks).toString("utf8");
    return text ? JSON.parse(text) : {};
  }

  function generateTempKey() {                                    // rejection sampling, as in the real route
    const ceiling = 256 - (256 % TEMP_KEY_CHARS.length);
    let out = "";
    while (out.length < TEMP_KEY_LENGTH) {
      for (const byte of crypto.getRandomValues(new Uint8Array(TEMP_KEY_LENGTH))) {
        if (byte >= ceiling) continue;
        out += TEMP_KEY_CHARS[byte % TEMP_KEY_CHARS.length];
        if (out.length === TEMP_KEY_LENGTH) break;
      }
    }
    return out;
  }

  const sqlNowMinus = (sec) => now() - sec * 1000;

  // ---- routes -------------------------------------------------------------------------------------------------

  async function sessionCreate(req, res) {
    const { apiKey, hostPublicKey, hostX25519Key, tempKey } = await body(req);
    if (!isAcceptedApiKey(apiKey)) return err(res, "Invalid API key");
    const { machineId } = parseApiKey(apiKey);
    const existing = sessions.get(apiKey);
    let pairedNow = false;
    if (existing?.hostPublicKey && hostPublicKey && existing.hostPublicKey !== hostPublicKey && tempKey) {
      const t = tempKeys.get(String(tempKey).toUpperCase());
      pairedNow = !!t && t.api_key === apiKey && t.expires_at > now();
    }
    const accepted = canReplaceHostKey({ stored: existing?.hostPublicKey || null, presented: hostPublicKey || null, pairedNow });
    const keyToWrite = accepted ? (hostPublicKey || null) : existing.hostPublicKey;
    const sealKeyToWrite = accepted ? (hostX25519Key || null) : null;
    const row = existing || { machineId, apiKey, hostPublicKey: null, hostX25519Key: null, tunnelUrl: null, localIp: null, publicIp: null, agentOnline: 1, agentSeenAt: null, lastAccessAt: null };
    // INSERT ... ON CONFLICT DO UPDATE with COALESCE, exactly as the SQL does
    row.tunnelUrl = null;
    row.hostPublicKey = keyToWrite ?? existing?.hostPublicKey ?? null;
    row.hostX25519Key = sealKeyToWrite ?? existing?.hostX25519Key ?? null;
    row.lastAccessAt = now();
    row.expiresAt = now() + 7 * 24 * 3600 * 1000;
    sessions.set(apiKey, row);
    return ok(res, { success: true, machineId });
  }

  async function sessionUpdate(req, res) {
    const b = await body(req);
    const { apiKey, tunnelUrl, localIp } = b;
    if (!isAcceptedApiKey(apiKey)) return err(res, "Invalid API key");
    const row = sessions.get(apiKey);
    const auth = await checkMutationAuth({ storedPublicKey: row?.hostPublicKey, body: b, now: now() });
    if (!auth.ok) return err(res, `Unauthorized: ${auth.reason}`, 403);
    if (row) { row.tunnelUrl = tunnelUrl; row.localIp = localIp || null; row.lastAccessAt = now(); }
    return ok(res, { success: true });
  }

  async function sessionHeartbeat(req, res) {
    const b = await body(req);
    const { apiKey, online } = b;
    if (!apiKey) return err(res, "Missing apiKey");
    if (!isAcceptedApiKey(apiKey)) return err(res, "Invalid API key");
    const row = sessions.get(apiKey);
    const auth = await checkMutationAuth({ storedPublicKey: row?.hostPublicKey, body: b, now: now() });
    if (!auth.ok) return err(res, `Unauthorized: ${auth.reason}`, 403);
    if (row) { row.agentOnline = online ? 1 : 0; row.agentSeenAt = now(); }
    return ok(res, { success: true });
  }

  async function sessionDelete(req, res) {
    const b = await body(req);
    const row = sessions.get(b.apiKey);
    const auth = await checkMutationAuth({ storedPublicKey: row?.hostPublicKey, body: b, now: now() });
    if (!auth.ok) return err(res, `Unauthorized: ${auth.reason}`, 403);
    sessions.delete(b.apiKey);
    return ok(res, { success: true });
  }

  async function tempKeyCreate(req, res) {
    const b = await body(req);
    const { apiKey, expiryMinutes = TEMP_KEY_DEFAULT_MINUTES } = b;
    if (!apiKey || !isAcceptedApiKey(apiKey)) return err(res, "Invalid API key");
    const head = normalizeApiKey(apiKey);
    const session = sessions.get(head);
    if (!session) return err(res, "Invalid API key");
    const auth = await checkMutationAuth({ storedPublicKey: session.hostPublicKey, body: b, now: now() });
    if (!auth.ok) return err(res, `Unauthorized: ${auth.reason}`, 403);
    session.agentOnline = 1; session.agentSeenAt = now();
    for (const [k, v] of tempKeys) if (v.api_key === apiKey) tempKeys.delete(k);   // one live code per key
    const expiresAt = now() + expiryMinutes * 60 * 1000;
    let tempKey;
    for (let i = 0; i < 10; i++) {
      tempKey = generateTempKey();
      if (!tempKeys.has(tempKey)) { tempKeys.set(tempKey, { api_key: apiKey, expires_at: expiresAt, created_at: now() }); break; }
    }
    return ok(res, { tempKey, expiresAt, expiryMinutes });
  }

  function tempKeyVerify(req, res, url, ip) {
    if (limited("tempKeyVerify", ip, VERIFY_FAIL_LIMIT)) return json(res, 429, { error: "Too many failed attempts. Try again shortly." }, { "Retry-After": "60" });
    const k = url.searchParams.get("k");
    if (!k) return err(res, "Missing temp key");
    const normalized = k.toUpperCase();
    if (!TEMP_KEY_PATTERN.test(normalized)) { recordFailure("tempKeyVerify", ip); return err(res, "Invalid temp key", 404); }
    const row = tempKeys.get(normalized);
    if (!row) { recordFailure("tempKeyVerify", ip); return err(res, "Invalid temp key", 404); }
    if (now() > row.expires_at) { tempKeys.delete(normalized); return err(res, "Temp key expired", 410); }
    failures.delete(`tempKeyVerify:${ip}`);
    return ok(res, { apiKey: row.api_key, tempKey: normalized });
  }

  async function tempKeyRemove(req, res) {
    const { tempKey } = await body(req);
    if (!tempKey) return err(res, "Missing temp key");
    const removed = tempKeys.delete(String(tempKey).toUpperCase());
    return ok(res, { success: true, removed });
  }

  async function connect(req, res, ip) {
    if (limited("connect", ip, CONNECT_FAIL_LIMIT)) return json(res, 429, { error: "Too many failed attempts. Try again shortly." }, { "Retry-After": "60" });
    const b = await body(req);
    let apiKey;
    let tempKey = b.tempKey || null;
    if (b.token) {
      if (b.token.length <= 10 && /^[A-Z0-9]+$/i.test(b.token)) {
        const normalized = b.token.toUpperCase();
        const row = tempKeys.get(normalized);
        if (!row) { recordFailure("connect", ip); return err(res, "Invalid or expired temp key", 401); }
        if (now() > row.expires_at) { tempKeys.delete(normalized); return err(res, "Temp key expired", 410); }
        apiKey = row.api_key; tempKey = normalized;
      } else {
        // Long tokens are AES-encrypted with the backend's APP_SECRET (CryptoJS). The stub has no such secret.
        recordFailure("connect", ip);
        return err(res, "Invalid or expired token", 401);
      }
    } else if (b.apiKey) {
      apiKey = b.apiKey;
    } else {
      return err(res, "Missing token or apiKey");
    }
    if (!isAcceptedApiKey(apiKey)) { recordFailure("connect", ip); return err(res, "Invalid API key", 401); }
    apiKey = normalizeApiKey(apiKey);
    failures.delete(`connect:${ip}`);
    const row = sessions.get(apiKey);
    if (!row) return err(res, "Session not found or expired", 404);
    const hostKeys = row.hostPublicKey ? { ed: row.hostPublicKey, x: row.hostX25519Key || null } : null;
    // No relay in the stub: a session without a tunnel is "server not ready", as when no agent is on the relay.
    if (!row.tunnelUrl) return err(res, "Server not ready. Please wait...", 503);
    if (row.agentOnline === 0) return err(res, "agent-offline", 503);
    if (row.agentSeenAt && row.agentSeenAt < sqlNowMinus(OFFLINE_GRACE_SEC)) return err(res, "agent-offline", 503);
    return ok(res, { tunnelUrl: row.tunnelUrl, apiKey, tempKey, localIp: row.localIp || null, hostKeys });
  }

  // ---- server -------------------------------------------------------------------------------------------------

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://stub");
    const ip = req.socket.remoteAddress || "unknown";
    const route = `${req.method} ${url.pathname}`;
    log.push({ t: now(), route });
    try {
      if (req.method === "OPTIONS") { res.writeHead(204, corsHeaders); return res.end(); }
      switch (route) {
        case "POST /api/session/create": return await sessionCreate(req, res);
        case "POST /api/session/update": return await sessionUpdate(req, res);
        case "POST /api/session/heartbeat": return await sessionHeartbeat(req, res);
        case "DELETE /api/session/delete": return await sessionDelete(req, res);
        case "POST /api/temp-key/create": return await tempKeyCreate(req, res);
        case "GET /api/temp-key/verify": return tempKeyVerify(req, res, url, ip);
        case "DELETE /api/temp-key/remove": return await tempKeyRemove(req, res);
        case "POST /api/connect": return await connect(req, res, ip);
        case "GET /api/webrtc/turn-credentials": return ok(res, { iceServers: [] });   // no TURN key: STUN-only, as upstream does
        case "GET /api/health": return ok(res, { status: "ok", stub: true });
        default: return err(res, `no such route in the stub: ${route}`, 404);
      }
    } catch (e) {
      return err(res, e?.message || String(e), 500);
    }
  });

  return {
    server,
    /** test hooks */
    sessions, tempKeys, log,
    listen(port = 0, host = "127.0.0.1") {
      return new Promise((resolve, reject) => {
        server.once("error", reject);
        server.listen(port, host, () => resolve(server.address().port));
      });
    },
    close() { return new Promise((r) => server.close(() => r())); },
  };
}

// Run as a program: node backend-stub.mjs [--port N] [--host 127.0.0.1]
if (import.meta.url === `file://${process.argv[1]}`) {
  const arg = (k, d) => { const i = process.argv.indexOf(k); return i > -1 ? process.argv[i + 1] : d; };
  const stub = createBackendStub();
  const port = await stub.listen(Number(arg("--port", 0)), arg("--host", "127.0.0.1"));
  console.log(JSON.stringify({ ready: true, url: `http://${arg("--host", "127.0.0.1")}:${port}`, stub: true }));
  const stop = async () => { await stub.close(); process.exit(0); };
  process.on("SIGINT", stop); process.on("SIGTERM", stop);
  process.stdin.on("end", stop); process.stdin.resume();
}
