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
- Needs Node with `node:sqlite` `function()` and `module.registerHooks` (developed on Node 26; the server runs 26.13.1).

## Verified (run on 2026-11-15)
- `node backend/test/backend.test.mjs`: 12 tests pass. Ten are the scenarios of `shared/tools/backend-stub.test.mjs` with the host's own client code (`host/cli/utils/token.js`); two are new (IP spoofing; fresh-file migrations plus cleanup).
- `node backend/test/hardening.test.mjs`: 8 tests pass (proxy IP trust, body limit, malformed input, 404/405/CORS, host-status and version, D1 bind rules, close and WAL files, stale-session cleanup, migration rollback), from an independent review of the first version.
- Mutations that turned tests red: ignoring the process clock; trusting a client `cf-connecting-ip`; believing `x-real-ip` from a non-loopback peer; skipping the IP check; skipping bind checks; deleting sessions by `lastAccessAt` only. Making `close()` non-idempotent did NOT go red (the database close is itself idempotent, so the guard is belt and braces).
- The in-memory stub test still passes (10).
- Keep-alive: one connection, a request, 12 s idle, a second request on the SAME connection returned 200 (the 10 s headers timeout does not cut an idle kept-alive connection).
- iOS app suite against this backend (simulator iPhone 16e, iOS 26.2): 72 unit tests (1 skipped) and 16 UI tests, 0 failures, including the pairing UI tests that go through `/api/connect`.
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

## Deployed (2026-11-15): https://9vibe.cc on the Hong Kong server
Layout (nothing under `web/` is edited; the server holds only what the mounted routes import):
- `/opt/node/current` Node v26.13.1 (official tarball, sha256 checked against nodejs.org's SHASUMS256.txt from the same site; the GPG signature was not checked). `/opt/9vibe/app/{backend,web/app/api,web/shared,web/migrations,node_modules/crypto-js}`, owned by root, read-only to the service.
- `9vibe-backend.service` runs as user `vibe` (no login shell, `ProtectSystem=strict`, only `/var/lib/9vibe` writable, 600 MB memory cap, restarts on failure), listening on 127.0.0.1:2310. Config and `APP_SECRET`: `/etc/9vibe/backend.env` (root:vibe, 640).
- Caddy 2.6.2 (Ubuntu package) terminates TLS (Let's Encrypt, obtained on first start) and proxies with `header_up X-Real-IP {remote_host}`; `/etc/caddy/Caddyfile` is the block shown above.
- `9vibe-backup.timer`: a consistent copy of the database every night at about 03:30 in `/var/backups/9vibe`, last 7 kept (same disk: protects against a bad deploy or a corrupted file, not against losing the server).
- Update: `shared/tools/deploy-backend.sh` (rsync, hardening tests on the server, restart, health check).
- Check: `node shared/tools/backend-live-check.mjs https://9vibe.cc` registers a throwaway session with the host's own client code, mints a code, resolves it, deletes the session.

Verified live: the check above (7 steps); HTTPS certificate valid, http redirects to https (308); 65 failures each with a forged `x-real-ip` and `cf-connecting-ip` still hit the limit at 60 (5 x 429); after a reboot the backend, Caddy, fail2ban, the timer, swap and the firewall all came back and `https://9vibe.cc/api/health` answered 200; the hardening suite passes on the server (Linux, Node 26.13.1, as user `vibe`).
NOT verified: from a phone or from mainland China (this Mac's network layer fakes every TCP connect, so an outside port scan from here is meaningless; the facts are `ss` showing 2310 and Caddy's admin port on 127.0.0.1 only, and ufw with no rule for them); load; certificate renewal (due in about 60 days, Caddy renews by itself, not seen yet); IPv6 (no AAAA record).

## What a host and the clients ask of the backend (enumerated 2026-11-15)
- Host: `session/create`, `session/update`, `session/heartbeat`, `session/delete`, `temp-key/create`, `temp-key/remove` (all mounted), plus two that are NOT: `GET /api/webrtc/turn-credentials` (only when a WebRTC offer arrives; the host treats a failure as "no TURN") and the signaling WebSocket `/signaling/ws/<head>` (the host retried 4 times in 40 s with back-off, then stopped; observed in a sandbox run, not a tight loop). Without them a host is reachable only over its tunnel/LAN address, never over RTC through the backend.
- iOS app: only `POST /api/connect`. Web client: also `host-status`, `version`, `temp-key/remove`, and `iap/*`, `admin/*` (not mounted; there is also no web client served at 9vibe.cc).
- The one-time-code QR the host shows encodes `https://9vibe.cc/login?k=<code>#<10-char code>`. The iOS scanner reads the part after `#`, so scanning inside the app works; opening that link in a phone browser shows the backend's 404 JSON, because 9vibe.cc serves the API only.

## Not done
- Not tested: legacy encrypted-token path with `APP_SECRET`, behaviour under load, slow-body limits over a real proxy, Caddy itself (config above is from its docs, not run).
- Not mounted: `/api/admin/*`, `/api/iap/*`, `/api/ota/*`, `/api/cleanup` (the interval in `index.js` replaces it), `/api/webrtc/turn-credentials` (the iOS client treats an empty answer as STUN-only).
- No signaling room (the Durable Object): `/api/connect` always sees "no agent on the relay", so a host that is only reachable over RTC is not found. Fine while hosts publish a tunnel/relay URL.
- Not run under load; `node:sqlite` is marked experimental by Node.
- No relay yet: the backend only brokers pairing. A host still has to publish a reachable address (today a cloudflared tunnel or a LAN address).
- The routes' module-level caches (10 s tunnel cache) live in one process only: run exactly one backend process per database.
