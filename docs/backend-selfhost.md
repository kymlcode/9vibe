# Self-hosted backend (no Cloudflare)

`backend/` runs the unmodified route handlers in `web/app/api/` in plain Node on a SQLite file, so the pairing/session backend can live on our own server. Nothing under `web/` was changed.

## How it works
- `cloudflareContext.js` replaces `@opennextjs/cloudflare`; `loaderHooks.js` (module.registerHooks) maps that import and the `@/` alias, so the routes load as they are.
- `d1Sqlite.js` gives `env.DB` the D1 shape the routes use (`prepare().bind().first()/all()/run()`) over `node:sqlite`. SQL `datetime('now'` is rewritten to the process clock, so tests can move time.
- `migrate.js` applies `schema/000_base.sql`, then `web/migrations/*.sql`, once each.
- Client IP: the routes read `cf-connecting-ip` for their failure limits. A client-sent value is always overwritten: with the socket address, or, when `VIBE9_BACKEND_TRUST_PROXY=1`, with `x-real-ip` read ONLY from a loopback peer and only if it is an IP (a loopback peer without a valid one gets 400, so a misconfigured proxy cannot pool every client into one bucket). Caddy passes a client's `X-Real-IP` through unless told otherwise, so the proxy must overwrite it:
  ```
  9vibe.cc {
    reverse_proxy 127.0.0.1:2310 {
      header_up X-Real-IP {remote_host}
    }
  }
  ```
- Limits: body 16 KB, headers 10 s, whole request 15 s, keep-alive 65 s (longer than a proxy's idle upstream connection). Shutdown drops connections still open after 5 s.
- `cleanup.js` (every 10 min) also deletes sessions with no heartbeat/access for 30 days: `session/create` takes any well-formed new key without a signature, so rows would otherwise fill the disk.
- `index.js` env: `VIBE9_BACKEND_PORT` (2310), `VIBE9_BACKEND_HOST` (127.0.0.1), `VIBE9_BACKEND_DB` (default `./backend.sqlite`, git-ignored), `VIBE9_BACKEND_TRUST_PROXY`, `APP_SECRET`/`TOKEN_SECRET`/`CRON_SECRET`.
- Needs Node with `node:sqlite` `function()` and `module.registerHooks` (developed on Node 26; the server has none installed yet: check the minimum before choosing its Node).

## Verified (run on 2026-11-15)
- `node backend/test/backend.test.mjs`: 12 tests pass. Ten are the scenarios of `shared/tools/backend-stub.test.mjs` with the host's own client code (`host/cli/utils/token.js`); two are new (IP spoofing; fresh-file migrations plus cleanup).
- `node backend/test/hardening.test.mjs`: 8 tests pass (proxy IP trust, body limit, malformed input, 404/405/CORS, host-status and version, D1 bind rules, close and WAL files, stale-session cleanup, migration rollback), from an independent review of the first version.
- Mutations that turned tests red: ignoring the process clock; trusting a client `cf-connecting-ip`; believing `x-real-ip` from a non-loopback peer; skipping the IP check; skipping bind checks; deleting sessions by `lastAccessAt` only. Making `close()` non-idempotent did NOT go red (the database close is itself idempotent, so the guard is belt and braces).
- The in-memory stub test still passes (10).
- Keep-alive: one connection, a request, 12 s idle, a second request on the SAME connection returned 200 (the 10 s headers timeout does not cut an idle kept-alive connection).
- The sandbox (`shared/tools/lib/sandbox.mjs`, `run-with-host.mjs --backend`) now runs THIS backend instead of the stand-in (`VIBE9_SANDBOX_STUB=1` for the old one). `ios/VibeTransport` `swift test` against it: 98 tests, 0 failures, live ones included.

## Found while doing it
- **The stub differed from the real route.** For a session that has no tunnel yet, the real `/api/connect` answers 200 with `tunnelUrl: null` and the host keys (for RTC-first clients); the stub answered 503 "Server not ready". The iOS `BackendClient` only knew the 503 and would have shown "bad reply" against the real backend; it now maps the null address to `notReady` (test `testRegisteredComputerWithoutAddressIsNotReady`, red without the fix). The web client (`connectTrust.js`) already skips key verification when there is no `tunnelUrl`. The stub itself is unchanged.
- **The session purge drops pins.** Deleting a session idle for 30 days also deletes its registered `hostPublicKey`; that HEAD is then first-come again (the host re-registers on its next start). Upstream never deleted sessions.
- **The base schema was never in the upstream repo** (migrations start with `ALTER TABLE`). `schema/000_base.sql` is reconstructed from the columns the code uses; not compared with a real D1 dump.

## Known differences from Workers/Next (left as they are)
- `HEAD /api/version` gives 405 and `/api/version/` gives 404 (Next would serve the GET and redirect).
- On a fresh database running hosts are invisible until they restart (`session/update` and `heartbeat` update 0 rows and still answer 200), and every `hostPublicKey` pin starts again as trust-on-first-use. A D1 export cannot be imported as is (no `schema_migrations` rows, so `001` fails with a duplicate column).
- `node:sqlite` is synchronous: a database locked by another process blocks the whole server for up to 2 s per request and then answers 500. Do not hold the file open elsewhere; back up with `sqlite3 backend.sqlite ".backup out.sqlite"` (short lock).
- Two backends in one process share the route modules' tunnel cache and failure counters (test-only concern).
- Per-address limits are weak against IPv6, as upstream.

## Not done
- Not tested: legacy encrypted-token path with `APP_SECRET`, behaviour under load, slow-body limits over a real proxy, Caddy itself (config above is from its docs, not run).
- Not mounted: `/api/admin/*`, `/api/iap/*`, `/api/ota/*`, `/api/cleanup` (the interval in `index.js` replaces it), `/api/webrtc/turn-credentials` (the iOS client treats an empty answer as STUN-only).
- No signaling room (the Durable Object): `/api/connect` always sees "no agent on the relay", so a host that is only reachable over RTC is not found. Fine while hosts publish a tunnel/relay URL.
- No TLS, no process manager, nothing deployed. Not run on the server. Not run under load; `node:sqlite` is marked experimental by Node.
- The routes' module-level caches (10 s tunnel cache) live in one process only: run exactly one backend process per database.
