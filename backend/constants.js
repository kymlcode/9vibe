// Defaults for the self-hosted backend. Everything here can be overridden by the caller or by VIBE9_BACKEND_* env.
export const DEFAULT_PORT = 2310;
export const DEFAULT_BIND_HOST = "127.0.0.1";
export const DEFAULT_DB_FILE = "backend.sqlite";
// The largest real request (host-status, 16 heads) is under 2 KB.
export const MAX_BODY_BYTES = 16 * 1024;
export const HEADERS_TIMEOUT_MS = 10_000;
export const REQUEST_TIMEOUT_MS = 15_000;
// Longer than a reverse proxy's idle upstream connection, or the proxy reuses a socket Node just closed (502).
export const KEEP_ALIVE_TIMEOUT_MS = 65_000;
export const SHUTDOWN_GRACE_MS = 5000;
// Rows with no host key are what unauthenticated junk looks like; a row with a key is a real host's pin, kept far longer
// (deleting it lets the next caller of session/create pin their own key to that HEAD).
export const KEYLESS_SESSION_IDLE_DAYS = 30;
export const KEYED_SESSION_IDLE_DAYS = 365;
// Successful writes that need no signature (session/create, temp-key/create on a keyless row): per client address.
export const WRITE_LIMIT = { limit: 30, windowMs: 60_000 };
export const WRITE_LIMIT_MAX_ADDRESSES = 20_000;
export const LIMITED_WRITE_ROUTES = new Set(["POST /api/session/create", "POST /api/temp-key/create"]);
// The host asks for 10 to 30 minutes; the route would store any number.
export const MAX_TEMP_KEY_MINUTES = 24 * 60;
// Node checks request timeouts only on this interval (default 30 s), so it bounds how late they fire.
export const CONNECTIONS_CHECK_INTERVAL_MS = 2000;
// node:sqlite is synchronous: this wait blocks the whole event loop.
export const SQLITE_BUSY_TIMEOUT_MS = 2000;
export const STATEMENT_CACHE_MAX = 200;
export const CLEANUP_INTERVAL_MS = 10 * 60 * 1000;
// Set by the reverse proxy (Caddy header_up) and only read when trustProxy is on.
export const PROXY_IP_HEADER = "x-real-ip";
export const LOOPBACK_ADDRESSES = new Set(["127.0.0.1", "::1", "::ffff:127.0.0.1"]);
// The header the unmodified routes read their client IP from (web/shared/utils/rateLimit.js).
export const ROUTE_IP_HEADER = "cf-connecting-ip";
// Env keys the mounted routes read through getCloudflareContext().env; nothing else is passed down.
export const ROUTE_ENV_KEYS = ["APP_SECRET", "TOKEN_SECRET", "CRON_SECRET", "BUILD_VERSION", "BUILD_TIME", "MIN_APP_VERSION_IOS", "MIN_APP_VERSION_ANDROID"];
// Admin, IAP, OTA and TURN routes are not mounted yet (see docs/backend-selfhost.md).
export const ROUTE_FILES = {
  "/api/session/create": "session/create",
  "/api/session/update": "session/update",
  "/api/session/heartbeat": "session/heartbeat",
  "/api/session/delete": "session/delete",
  "/api/temp-key/create": "temp-key/create",
  "/api/temp-key/verify": "temp-key/verify",
  "/api/temp-key/remove": "temp-key/remove",
  "/api/connect": "connect",
  "/api/host-status": "host-status",
  "/api/version": "version",
};
