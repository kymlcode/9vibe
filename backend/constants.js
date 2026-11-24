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

// ---- relay (docs/relay-design.md) ----
export const RELAY_HOST_PATH = "/relay/host";
export const RELAY_DATA_PATH = "/relay/data";
export const RELAY_CLIENT_PATHS = new Set(["/socket.io", "/socket.io/"]);
export const RELAY_HEAD_HEADER = "x-9vibe-head";
export const RELAY_HEAD_QUERY = "h";
// A key HEAD only (sk-xxxxxxxx-xxxxxxxx): a value that also carries a TAIL is refused, never routed or logged.
export const RELAY_HEAD_PATTERN = /^sk-[a-z0-9]{8}-[a-np-z1-9]{8}$/;
export const RELAY_LABEL = "9vibe-relay-v1";
export const RELAY_NONCE_BYTES = 32;
export const RELAY_HELLO_TIMEOUT_MS = 10_000;
export const RELAY_PAIR_TIMEOUT_MS = 10_000;
// The host's Socket.IO accepts 100 MB per message; the relay is deliberately smaller (tiles and file chunks are far below it).
export const RELAY_MAX_PAYLOAD = 16 * 1024 * 1024;
export const RELAY_MAX_PENDING_PER_HEAD = 8;
export const RELAY_MAX_LEGS_PER_HEAD = 16;
export const RELAY_MAX_LEGS_PER_ADDRESS = 8;
export const RELAY_NEW_CONNECTIONS = { limit: 30, windowMs: 60_000 };
// A leg that has not answered the previous ping by the next tick is dropped: 25 to 50 s for a dead connection.
export const RELAY_PING_INTERVAL_MS = 25_000;
// Control frames are tiny JSON ({hello}); nothing a host sends needs more.
export const RELAY_CONTROL_MAX_PAYLOAD = 4 * 1024;
export const RELAY_CONTROL_NEW_CONNECTIONS = { limit: 60, windowMs: 60_000 };
export const RELAY_MAX_UNAUTHENTICATED_CONTROL = 64;
// Waiting plus paired client legs, in total and per address. Waiting legs are not read, so this bounds memory.
export const RELAY_MAX_CLIENT_LEGS_TOTAL = 512;
// A closing leg whose partner is paused or silent is cut after this long instead of lingering for the close handshake.
export const RELAY_LINGER_TERMINATE_MS = 2000;
// Pause the sender when the receiver has this much queued, resume below the low mark.
export const RELAY_HIGH_WATER_BYTES = 4 * 1024 * 1024;
export const RELAY_LOW_WATER_BYTES = 1024 * 1024;
export const RELAY_BACKPRESSURE_POLL_MS = 20;
export const RELAY_CLOSE = { badAuth: 4401, noHost: 4404, replaced: 4409, tooMany: 4429, tryAgain: 1013 };
export const RELAY_DEFLATE = { threshold: 1024, zlibDeflateOptions: { level: 1 }, serverNoContextTakeover: true, clientNoContextTakeover: true, concurrencyLimit: 10 };

// ---- Stage 4b: end-to-end encrypted cross-computer workspace sync vault ----
export const VAULT_PATH = "/api/vault/workspace";
export const VAULT_MAX_BODY_BYTES = 512 * 1024;
export const VAULT_MAX_CIPHERTEXT_CHARS = 700 * 1024;
export const VAULT_SIGNATURE_LABEL = "9vibe-vault-v1";
export const VAULT_SKEW_MS = 5 * 60 * 1000;
export const VAULT_WRITE_LIMIT = { limit: 60, windowMs: 60_000 };
export const VAULT_IDLE_DAYS = 365;
export const VAULT_PUB_HEADER = "x-9vibe-vault-pub";
export const VAULT_TS_HEADER = "x-9vibe-vault-ts";
export const VAULT_SIG_HEADER = "x-9vibe-vault-sig";
