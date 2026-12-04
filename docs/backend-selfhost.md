# Self-hosted backend (no Cloudflare)

`backend/` runs the unmodified route handlers in `web/app/api/` in plain Node on a SQLite file, so the pairing/session backend can live on our own server. Nothing under `web/` was changed.

## How it works
- `cloudflareContext.js` replaces `@opennextjs/cloudflare`; `loaderHooks.js` (module.registerHooks) maps that import and the `@/` alias, so the routes load as they are.
- `d1Sqlite.js` gives `env.DB` the D1 shape the routes use (`prepare().bind().first()/all()/run()`) over `node:sqlite`. SQL `datetime('now'` is rewritten to the process clock, so tests can move time.
- `migrate.js` applies all sorted `backend/schema/*.sql` files (`000_base.sql`, `001_sync_vaults.sql`, …), then `web/migrations/*.sql`, once each.
- **Stage 4b Encrypted Sync Vault (`GET|PUT|DELETE /api/vault/workspace`, 2026-11-24)**: zero-knowledge, accountless cross-computer workspace & notes sync stored in `sync_vaults` (`backend/vault/vaultRoutes.js`, `backend/schema/001_sync_vaults.sql`; nothing under `web/` touched). Every request carries `x-9vibe-vault-pub` (raw 32-byte Ed25519 public key), `x-9vibe-vault-ts` (5-minute skew guard), and `x-9vibe-vault-sig` over `"9vibe-vault-v1\n<METHOD>\n<PATH>\n<vaultId>\n<timestampMs>\n<sha256Hex(body)>"`; `vault_id` is cryptographically bound to `hex(sha256(rawPub)[0..16])`. `PUT` runs an atomic SQLite `BEGIN IMMEDIATE` CAS check (`baseRevision`), returning `409` with the latest ciphertext on conflict for client-side LWW merge. Body limit `512 KiB`, per-IP write rate limiter (`60/min`), dormant vaults purged after `365` idle days by `cleanup.js`.
- Verified (2026-11-24): `node backend/test/backend.test.mjs` (**12/12**), `node backend/test/hardening.test.mjs` (**10/10**), `node backend/test/vault.test.mjs` (**2/2**: Ed25519 auth/tamper/skew rejection, GET/PUT/CAS-409/DELETE, vault isolation, oversized body/malformed ciphertext rejection, dormant disk cleanup), plus live Swift↔Node `VaultSyncClientTests` (**2/2**) and iOS simulator UI test `testStage4bCloudSyncEndToEndAgainstLiveBackend` against this backend (`run-with-host.mjs --backend`).
- **Deployed & verified live on `https://9vibe.cc` (2026-11-24)** via `shared/tools/deploy-backend.sh` (staging on Hong Kong Linux server passed `hardening` **10/10**, `relay` **25/25**, `vault` **2/2**; `9vibe-backend.service` `active`, `/api/health` 200) and `node shared/tools/backend-live-check.mjs https://9vibe.cc` (**13/13** live checks passed, including live HTTPS `/api/vault/workspace` 401 refusal, signed GET/PUT/CAS-409/DELETE round-trip & cleanup).
- Client IP: the routes read `cf-connecting-ip` for their failure limits. A client-sent value is always overwritten: with the socket address, or, when `VIBE9_BACKEND_TRUST_PROXY=1`, with `x-real-ip` read ONLY from a loopback peer and only if it is an IP (a loopback peer without a valid one gets 400, so a misconfigured proxy cannot pool every client into one bucket). Caddy passes a client's `X-Real-IP` through unless told otherwise, so the proxy must overwrite it:
  ```
  9vibe.cc {
    reverse_proxy 127.0.0.1:2310 {
      header_up X-Real-IP {remote_host}
    }
  }
  ```
- Limits: body 16 KB (an oversized body gets its connection reset, behind Caddy a 502, not a 413), headers 10 s and whole request 15 s (Node checks every 2 s, set by `connectionsCheckingInterval`; its default of 30 s made them 30 s, measured), keep-alive 65 s, a pairing code lives 1 minute to 24 hours (anything else is 400: the route would store any number, and one above 2^53 cannot be read back). Shutdown drops connections still open after 5 s.
- Unsigned writes (`session/create`, `temp-key/create`): 30 per minute per client address, then 429. The routes themselves only count FAILURES, and `session/create` accepts a new key without a signature, so without this one address could create rows as fast as it can send. This bounds the rate per address, not the total: many addresses can still grow the database, slowly, and nothing alarms on disk use.
- `cleanup.js` (every 10 min): expired codes; admin-login rows; sessions with NO host key idle 30 days (junk); sessions WITH a host key idle 365 days (a real host's pin: deleting it lets the next caller of `session/create` pin their own key to that HEAD and lock the real host out, so it is kept long; a host that heartbeats is never idle); codes whose session is gone.
- `index.js` env: `VIBE9_BACKEND_PORT` (2310), `VIBE9_BACKEND_HOST` (127.0.0.1), `VIBE9_BACKEND_DB` (default `./backend.sqlite`, git-ignored), `VIBE9_BACKEND_TRUST_PROXY`, `APP_SECRET`/`TOKEN_SECRET`/`CRON_SECRET`.
- Needs Node with `node:sqlite` `function()` and `module.registerHooks` (developed on Node 26; the server runs 26.13.1).

## Verified (run on 2026-11-15)
- `node backend/test/backend.test.mjs`: 12 tests pass. Ten are the scenarios of `shared/tools/backend-stub.test.mjs` with the host's own client code (`host/cli/utils/token.js`); two are new (IP spoofing; fresh-file migrations plus cleanup).
- `node backend/test/hardening.test.mjs`: 10 tests pass (proxy IP trust, body limit, malformed input, 404/405/CORS, host-status and version, D1 bind rules, close and WAL files, session/code cleanup policy, per-address write limit, code lifetime, migration rollback), from an independent review of the first version.
- Mutations that turned tests red (also: removing the write limit, the lifetime check, the keyless/keyed split, the orphan-code delete): ignoring the process clock; trusting a client `cf-connecting-ip`; believing `x-real-ip` from a non-loopback peer; skipping the IP check; skipping bind checks; deleting sessions by `lastAccessAt` only. Making `close()` non-idempotent did NOT go red (the database close is itself idempotent, so the guard is belt and braces).
- The in-memory stub test still passes (10).
- Keep-alive: one connection, a request, 12 s idle, a second request on the SAME connection returned 200 (the 10 s headers timeout does not cut an idle kept-alive connection).
- iOS app suite against this backend (simulator iPhone 16e, iOS 26.2): 72 unit tests (1 skipped) and 16 UI tests, 0 failures, including the pairing UI tests that go through `/api/connect`.
- The sandbox (`shared/tools/lib/sandbox.mjs`, `run-with-host.mjs --backend`) now runs THIS backend instead of the stand-in (`VIBE9_SANDBOX_STUB=1` for the old one). `ios/VibeTransport` `swift test` against it: 98 tests, 0 failures, live ones included.

## Found while doing it
- **The stub differed from the real route.** For a session that has no tunnel yet, the real `/api/connect` answers 200 with `tunnelUrl: null` and the host keys (for RTC-first clients); the stub answered 503 "Server not ready". The iOS `BackendClient` only knew the 503 and would have shown "bad reply" against the real backend; it now maps the null address to `notReady` (test `testRegisteredComputerWithoutAddressIsNotReady`, red without the fix). The web client (`connectTrust.js`) already skips key verification when there is no `tunnelUrl`. The stub itself is unchanged.
- **Remaining purge risk.** After 365 idle days a host's pin is deleted and that HEAD becomes first-come. A host that is merely switched off for a year loses its pin that way; its next start re-registers only if no one else got there first. Upstream never deleted sessions.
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
- `ws` 8.23.0 is a runtime dependency on the server (pinned in `/opt/9vibe/app/package.json`, installed with `npm install --ignore-scripts`).
- Update: `shared/tools/deploy-backend.sh` uploads to `/opt/9vibe/staging`, runs the hardening and relay suites there as `vibe`, and only if they pass copies to `/opt/9vibe/app` and restarts (proved: a deliberately failing test made the script exit 1 and left the live files and the service untouched). It uploads the working tree, not a commit.
- Restore: `systemctl stop 9vibe-backend`; remove any `backend.sqlite-wal` and `-shm`; copy a file from `/var/backups/9vibe` to `/var/lib/9vibe/backend.sqlite`; `chown vibe:vibe`, `chmod 600`; `systemctl start 9vibe-backend`. The backup script refuses to run (and rotates nothing) when the database is missing or empty; it runs as `vibe` with `-readonly`.
- Check: `node shared/tools/backend-live-check.mjs https://9vibe.cc` registers a throwaway session with the host's own client code, mints a code, resolves it, deletes the session.

Verified live: the check above (7 steps); HTTPS certificate valid, http redirects to https (308); 65 failures each with a forged `x-real-ip` and `cf-connecting-ip` still hit the limit at 60 (5 x 429); after a reboot the backend, Caddy, fail2ban, the timer, swap and the firewall all came back and `https://9vibe.cc/api/health` answered 200; the hardening suite passes on the server (Linux, Node 26.13.1, as user `vibe`). The unit now has `UMask=0077`, an empty capability set, a system-call filter and more (`systemd-analyze security`: 2.0, "OK"); the database and backup directories are mode 700, files 600.
NOT verified: from a phone or from mainland China (this Mac's network layer fakes every TCP connect, so an outside port scan from here is meaningless; the facts are `ss` showing 2310 and Caddy's admin port on 127.0.0.1 only, and ufw with no rule for them); load; certificate renewal (due in about 60 days, Caddy renews by itself, not seen yet); IPv6 (no AAAA record).

**BBR (2026-12-04).** `/etc/sysctl.d/98-tao-bbr.conf` sets `net.ipv4.tcp_congestion_control = bbr`; the queue discipline stays `fq_codel`. Measured through the relay, server to the owner's home, one WebSocket over 443 for 8 s, in turns: cubic 43 and 66, bbr 101 and 110, cubic 62 and 50, bbr 109 and 107 Mbit/s. Only connections opened afterwards use it. Undo: delete the file, `sysctl -w net.ipv4.tcp_congestion_control=cubic`. Not verified: a phone on 5G, and a reboot (only `systemd-sysctl` was restarted, which read the file).

## What a host and the clients ask of the backend (enumerated 2026-11-15)
- Host: `session/create`, `session/update`, `session/heartbeat`, `session/delete`, `temp-key/create`, `temp-key/remove` (all mounted), plus two that are NOT: `GET /api/webrtc/turn-credentials` (only when a WebRTC offer arrives; the host treats a failure as "no TURN") and the signaling WebSocket `/signaling/ws/<head>` (the host retried 4 times in 40 s with back-off, then stopped; observed in a sandbox run, not a tight loop). Without them a host is reachable only over its tunnel/LAN address, never over RTC through the backend.
- iOS app: only `POST /api/connect`. Web client: also `host-status`, `version`, `temp-key/remove`, and `iap/*`, `admin/*` (not mounted; there is also no web client served at 9vibe.cc).
- The one-time-code QR the host shows encodes `https://9vibe.cc/login?k=<code>#<10-char code>`. The iOS scanner reads the part after `#`, so scanning inside the app works; opening that link in a phone browser shows the backend's 404 JSON, because 9vibe.cc serves the API only.

## Not done
- Not tested: legacy encrypted-token path with `APP_SECRET`, behaviour under load, slow-body limits over a real proxy. Not changed: Caddy's admin API on 127.0.0.1:2019 is unauthenticated and reachable from inside the backend's sandbox (a compromised backend could reconfigure the proxy; moving it to a unix socket was not tried on the live proxy).
- Not mounted: `/api/admin/*`, `/api/iap/*`, `/api/ota/*`, `/api/cleanup` (the interval in `index.js` replaces it), `/api/webrtc/turn-credentials` (the iOS client treats an empty answer as STUN-only).
- No signaling room (the Durable Object): `/api/connect` always sees "no agent on the relay", so a host that is only reachable over RTC is not found. Fine while hosts publish a tunnel/relay URL.
- Not run under load; `node:sqlite` is marked experimental by Node.
- The relay (`backend/relay/`, `docs/relay-design.md`) runs inside this backend. A host that publishes the backend's own origin is reached through it; the signaling WebSocket and TURN are still not served.
- The routes' module-level caches (10 s tunnel cache) live in one process only: run exactly one backend process per database.

## Phase 1 Self-hosted User Authentication & Entitlement Skeleton (2026-11-30)
- **Added (`backend/schema/002_auth_and_billing.sql`, `backend/auth/tokens.js`, `backend/auth/mailer.js`, `backend/auth/providers.js`, `backend/auth/authRoutes.js`, `backend/createBackend.js`, `backend/cleanup.js`, `backend/constants.js`, `backend/deploy/backend.env.example`, `shared/tools/deploy-backend.sh`)** — zero changes under `web/`:
  - **4 sign-in providers**: Email 6-digit OTP (primary, Resend HTTP API or webhook adapter, 45 s cooldown, 5-attempt lockout, HMAC-SHA256 hashed codes), Sign in with Apple (native RS256 JWKS verification against `appleid.apple.com`, audience + SHA-256 nonce check), Google OAuth 2.0 + double-PKCE, and GitHub OAuth 2.0 + double-PKCE (verified-only email merge to prevent pre-account takeover; strict `ninevibe://auth/callback` & loopback redirect allowlist).
  - **Sessions & tokens**: Ed25519-signed short-lived JWT access tokens (15 min) + single-use opaque refresh tokens (90 days, SHA-256 hashed) with family replay/reuse revocation, multi-device session listing/revocation, identity linking/unlinking (refuses unlinking last method), host `apiKeyHead` binding (`user_hosts`), and Apple-compliant permanent account deletion (`DELETE /api/auth/account` with `confirm: "DELETE"`).
  - **Phase 2 billing/entitlement skeleton**: `billing_customers`, `entitlements`, and `billing_events` tables pre-designed for Apple StoreKit 2, Creem (3-day free trial), and Alipay, plus Ed25519-signed `entitlementToken` (24h offline-verifiable JWT) returned on login/refresh/`GET /api/me`. Gating flags (`requireAuth`, `requireSubscription`) remain `false` for now.
- **Verified (2026-11-30)**:
  - `node backend/test/auth.test.mjs` (**4/4**), `backend.test.mjs` (**12/12**), `hardening.test.mjs` (**10/10**), `vault.test.mjs` (**2/2**), `relay.test.mjs` (**25/25**); `npx eslint` on all backend files (**0 errors, 0 warnings**).
  - Live Swift↔Node interop via `(cd ios/VibeTransport && swift test)` (`AuthClientTests` **4/4**, total **394 executed, 15 skipped, 0 failures**), including CryptoKit Ed25519 verification of backend-issued `entitlementToken`.
- **Deployed & verified live on `https://9vibe.cc` (2026-11-30)**:
  - Configured `/etc/9vibe/backend.env` (`root:vibe`, mode `640`, secrets kept strictly outside git) with `AUTH_ISSUER`, `RESEND_API_KEY`, `AUTH_EMAIL_FROM`, `APPLE_AUTH_CLIENT_IDS=cc.9vibe.ios,cc.9vibe.mac`, `GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET`, and `GITHUB_CLIENT_ID`/`GITHUB_CLIENT_SECRET`.
  - Deployed via `shared/tools/deploy-backend.sh` (staging on Hong Kong Linux server passed `hardening` **10/10**, `relay` **25/25**, `vault` **2/2**, `auth` **4/4**; `9vibe-backend.service` `active`, `/api/health` 200).
  - Verified live HTTPS endpoints: `GET https://9vibe.cc/api/auth/providers` returns `{"emailOtp":true,"apple":true,"google":true,"github":true}` + persisted Ed25519 `entitlementPublicKey`; `GET /api/auth/oauth/google/start` and `/github/start` return `HTTP/2 302` to `accounts.google.com` and `github.com` with S256 PKCE; `GET /api/me` refuses unauthenticated requests (`401`); `POST /api/auth/apple` refuses malformed tokens (`400`); `node shared/tools/backend-live-check.mjs https://9vibe.cc` passed **13/13**.
- **NOT verified**: Sending a live Resend OTP email to a real inbox (confirming DNS verification of `auth@9vibe.cc` in Resend), completing an interactive Google/GitHub browser OAuth sign-in round-trip, and verifying a live Apple `identityToken` minted on physical hardware.


## 2026-11-30 — Avatar Caching/Serving, Pre-Minted JSON OAuth Start & Safe Verified Account Merge

- **What changed**:
  - **Avatar caching & self-hosted serving (`backend/schema/003_user_avatar_cache.sql`, `backend/auth/authRoutes.js`)**: Added `avatar_blob`, `avatar_mime`, and `avatar_updated_at` on `users`; added `ensureUserAvatarCached()` (best-effort HTTPS download with 6 s timeout, 512 KB cap, image MIME allowlist, private-host SSRF block) called on OAuth login/link, Apple/Email verify, and lazily on `GET /api/me` for existing users; added `GET /api/auth/avatar/:userId` with `ETag`, `304 Not Modified`, and `Cache-Control: public, max-age=86400`; updated `serializeUser` to return `${issuer}/api/auth/avatar/:userId?v=...` when cached.
  - **Pre-minted OAuth start (`POST /api/auth/oauth/:provider/start`)**: Added JSON `POST` mode alongside existing `GET` redirect so macOS (with `http://127.0.0.1:<port>/callback`) and iOS obtain direct `accounts.google.com` / `github.com` `authorizeUrl`s before opening the browser, eliminating `about:blank` redirect stalls.
  - **Safe verified account merge (`resolveOrLinkIdentity`, `handleEmailStart`)**: When a signed-in user interactively authenticates another provider (`google`, `github`, `apple`, or `email_otp`) that was previously attached to a separate account, atomically reassigns the verified identity (refusing `409` only when both accounts have live active/trialing subscriptions), preserves earliest `trial_used_at`, migrates `user_hosts`/non-conflicting `entitlements`/`billing_customers`, backfills `display_name`/`avatar_url`/`avatar_blob`/`email`, revokes sessions on orphaned duplicate accounts, and marks them `status = 'merged'`.
- **Verified**:
  - `node --test backend/test/auth.test.mjs backend/test/backend.test.mjs backend/test/hardening.test.mjs backend/test/vault.test.mjs backend/test/relay.test.mjs`: **54/54 passed** (incl. new test covering `POST` loopback OAuth start, cached avatar `ETag`/`304`, multi-provider account merge preserving `trial_used_at` + hosts + avatar, and dual-paid `409` guard); `npx eslint backend/`: 0 errors.
  - Deployed live to `https://9vibe.cc` via `sh shared/tools/deploy-backend.sh` (staging tests `hardening 10/10`, `relay 25/25`, `vault 2/2`, `auth 5/5`; service `active`; `backend-live-check.mjs`: **13/13 passed**); verified live `POST /api/auth/oauth/{google,github}/start` with loopback `redirectUri` returns direct Google/GitHub `authorizeUrl` JSON.
- **NOT verified**: Interactive browser OAuth merge of the existing live test users on `9vibe.cc` and live upstream Google/GitHub avatar fetch latency from Hong Kong to real user accounts.


## 2026-11-30 — Triple-Delivery OAuth Polling (`POST /api/auth/oauth/poll`), Desktop HTTPS Bridge & Non-Blocking Callback Avatars

- **What changed**:
  - **PKCE-verified OAuth polling (`backend/schema/004_oauth_poll_result.sql`, `backend/constants.js`, `backend/auth/authRoutes.js`)**: Added `result_code`, `result_error`, and `result_error_description` on `oauth_states` (with `client_state, created_at` index), raised `AUTH_OAUTH_STATE_TTL_MS` to 15 min and `AUTH_OAUTH_CODE_TTL_MS` to 5 min for slow password/2FA browser logins, added `AUTH_POLL_IP_LIMIT` (`600 / 15m`), and added `POST /api/auth/oauth/poll` (verifies `codeVerifier` against `client_challenge` S256 before returning `{ status: "pending" | "ready" | "consumed" | "error" | "expired", code?, mode?, provider?, error?, errorDescription? }`).
  - **Non-blocking callback & Desktop HTTPS bridge (`backend/auth/authRoutes.js`)**: `handleOAuthCallback` now records `result_code`/`result_error` on `oauth_states` and kicks off avatar caching non-blockingly in the callback (still awaited during `handleOAuthExchange`) so redirect stays instant. For macOS loopback callbacks (`http://127.0.0.1:<port>/callback`), instead of a bare `302` that breaks under local proxies or leaves the browser on an untitled page, the server now serves a T3-styled HTTPS bridge page on `https://9vibe.cc` that posts to the loopback listener (`fetch(..., { mode: "no-cors", keepalive: true })`), auto-triggers `ninevibe://auth/callback?...` to foreground 9Vibe via LaunchServices, provides a manual `"Return to 9Vibe / 返回 9Vibe"` button, and attempts `window.close()`.
- **Verified**:
  - `node --test backend/test/auth.test.mjs backend/test/backend.test.mjs backend/test/hardening.test.mjs backend/test/vault.test.mjs backend/test/relay.test.mjs`: **54/54 passed**; `npx eslint backend/`: 0 errors.
  - Deployed live to `https://9vibe.cc` via `sh shared/tools/deploy-backend.sh` (staging tests `hardening 10/10`, `relay 25/25`, `vault 2/2`, `auth 5/5`; `9vibe-backend.service` `active`; `node shared/tools/backend-live-check.mjs https://9vibe.cc`: **13/13 passed**).
- **NOT verified**: Live password + 2FA browser OAuth login round-trip through Google/GitHub back to physical macOS/iOS devices under real proxy software (e.g. Clash/Surge).


## 2026-12-02 — TAO Cloud Connect Broker (T3-Code-Style DPoP Minting + 1st-Phone-QR Gate)

- **What changed**:
  - **Schema (`backend/schema/005_cloud_connect.sql`)**: Added `users.first_mobile_paired_at` and `user_hosts.first_qr_paired_at` (preserved across account merges in `resolveOrLinkIdentity`).
  - **Relay Control-Leg RPC (`backend/relay/hub.js`, `backend/createBackend.js`, `backend/constants.js`)**: Added `hub.requestCloudMint(apiHead, proof, timeoutMs)` forwarding `{ t: "cloudMint", reqId, proof }` over the host's Ed25519-authenticated `/relay/host` WebSocket and resolving `{ t: "cloudMintResult", reqId, status, body }` with per-host pending cap (`16`) and clean teardown on disconnect/replace/shutdown; kept `RELAY_CONTROL_MAX_PAYLOAD` at 4 KB (`cloudMintResult` is < 800 B).
  - **Trusted-Broker Endpoints (`backend/auth/tokens.js`, `backend/auth/authRoutes.js`, `backend/test/cloudConnect.test.mjs`, `shared/tools/deploy-backend.sh`)**:
    - Exposed `cloudMintPublicKey` in `GET /api/auth/providers`.
    - Added `GET /api/me/hosts` returning `{ ok, firstMobilePairedAt, hosts }` with live `online` presence (`hub.presence` + `sessions`), `firstQrPairedAt`, `canAutoConnect`, and pinned `hostKeys`.
    - Enhanced `POST /api/me/hosts` to accept optional host-signed `hostProof` (`9vibe-cloud-link-v1`) + `hasPairedPhone: true` (verifying against `sessions.hostPublicKey`) so Macs that already QR-paired a phone unlock account auto-connect automatically.
    - Added `POST /api/me/hosts/:head/confirm-qr-pair` (called after the 1st phone completes QR pairing) to unlock `first_qr_paired_at` & `users.first_mobile_paired_at`.
    - Added `POST /api/me/hosts/:head/connect`: enforces account ownership + mandatory 1st-phone QR gate (`403 first_qr_pairing_required` until unlocked), signs short-lived (120s) DPoP-bound `9vibe-cloud-mint-req+jwt` (`cnf.jkt = sha256Base64Url(clientPublicKey)`), reaches the host over Relay RPC (or anti-SSRF non-self-loop `https://` fallback for `cloudflared`), verifies the host's signed `9vibe-cloud-mint-res+jwt` against `sessions.hostPublicKey`, and returns single-use `bootstrapToken` + `hostKeys` + `tunnelUrl` without ever handling permanent host `TAIL`.
- **Verified**:
  - Local backend tests: `node --test backend/test/{cloudConnect,auth,relay,vault,hardening,backend}.test.mjs` — **57/57 passed, 0 failures**.
  - Production deploy via `sh shared/tools/deploy-backend.sh` to `https://9vibe.cc`: staging passed **hardening (10/10), relay (25/25), vault (2/2), auth (5/5), cloudConnect (3/3)**, `9vibe-backend.service` restarted `active`.
  - Live verification: `GET https://9vibe.cc/api/auth/providers` returns `cloudMintPublicKey`, and `node shared/tools/backend-live-check.mjs https://9vibe.cc` passed **13/13 checks**.
- **NOT verified**: Live production round-trip between a signed-in physical iPhone (2nd device) and a signed-in Mac over `https://9vibe.cc` (verified end-to-end against real `createBackend` + real `relayClient` + real host `/api/cloud/mint` in `host/test/cloudConnect.test.mjs`).


## 2026-12-02 — Monochrome Pixel-Art TAO Browser OAuth Completion Page Redesign

- **What changed**:
  - Redesigned `sendDesktopBridgeHtml` and `sendOAuthErrorHtml` in `backend/auth/authRoutes.js`: removed the blue gradient banner, blue button, and all legacy `9Vibe` branding in favor of a monochrome minimalist pixel-art TAO aesthetic (subtle dot-matrix grid, crisp inline pixel TAO emblem & checkmark/alert SVGs, status pill, bilingual copy `"登录授权已完成"` / `"Authorization complete"`, high-contrast monochrome capsule CTA `"返回 TAO · 开掏！"`), supporting both Light and Dark `prefers-color-scheme`.
- **Verified**:
  - Visually verified Light & Dark rendered previews (`728×522`) via `html_preview`.
  - Local `node --test backend/test/{cloudConnect,auth,relay,vault,hardening,backend}.test.mjs`: **57/57 passed**.
  - Deployed live to `https://9vibe.cc` via `sh shared/tools/deploy-backend.sh` (remote server tests: `hardening 10/10`, `relay 25/25`, `vault 2/2`, `auth 5/5`, `cloudConnect 3/3`, `9vibe-backend active`, `{"status":"ok"}`), followed by `node shared/tools/backend-live-check.mjs https://9vibe.cc`: **13/13 checks passed**.
- **NOT verified**: Live desktop browser OAuth redirect tab in Safari/Chrome against production `https://9vibe.cc`.


## 2026-12-02 — Authentic TAO Brand Lockup on Browser OAuth Completion Page

- **What changed**:
  - Replaced the placeholder `[T]` pixel SVG on the browser OAuth completion & error pages (`backend/auth/authRoutes.js`) with `TAO_BRAND_LOCKUP_SVG` extracted verbatim from `docs/brand/tao-brand-assets-kit/02_in_app_ui/tao-horizontal-for-{light,dark}-bg.svg` (stepping pixel blocks with purple accent `--tao-spark`: `#8b46f6` light / `#a15ffc` dark, `--tao-ink`: `#14151b` light / `#ffffff` dark) and updated the `<link rel="icon">` SVG favicon (`TAO_FAVICON_DATA_URI`) to match.
- **Verified**:
  - Visually verified both Light and Dark renders via `html_preview`.
  - `node --test backend/test/{cloudConnect,auth,relay,vault,hardening,backend}.test.mjs`: **57/57 passed**.
  - Deployed live to `https://9vibe.cc` via `sh shared/tools/deploy-backend.sh` (`9vibe-backend.service` `active`) and verified `node shared/tools/backend-live-check.mjs https://9vibe.cc` (**13/13 checks passed**) plus `curl -sS "https://9vibe.cc/api/auth/oauth/google/callback?error=access_denied"` confirming `brand-lockup`, `tao-spark`, `#8b46f6`, and `#a15ffc` live in production.
- **NOT verified**: Interactive OAuth browser redirect tab in Safari/Chrome against production `https://9vibe.cc`.
