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
export const SESSION_IDLE_DAYS = 30;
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
