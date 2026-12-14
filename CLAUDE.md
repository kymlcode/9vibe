# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

9Vibe: remote terminal, desktop and file explorer for a computer, used from a phone or browser. It is a derivative of `decolua/9remote` (Apache-2.0, baseline commit `29ff890`, see `NOTICE` and `shared/UPSTREAM_BASELINE.txt`), de-branded, plus a new native iOS client.

- `host/`: Node.js CLI (bin `9vibe`) that runs on the user's computer. PTY terminals, screen streaming, file explorer, AI-agent integrations. Local server on port **2308**.
- `web/`: Next.js (React 19) app deployed to Cloudflare Workers through OpenNext. It is both the browser client and the backend (session/pairing API on D1, signaling Durable Object). The backend only brokers: terminal, file and screen data flow host to client directly.
- `desktop/`: Tauri shell that launches the host and shows its UI.
- `mac/`: native SwiftUI menu bar app for the computer side (starts or attaches to the host, pairing code and QR, device approval, permission status); `docs/mac-app.md`. Logic in `mac/MacCore` (`swift test`), the app in `mac/App`.
- `android/`: native Android client (Kotlin, ours), in progress: `protocol` and `transport` modules and the `app` (pairing, computers, terminal; remote desktop next); `docs/android-app.md`.
- `ios/`: native SwiftUI client (ours, not from upstream). Layers: `VibeProtocol` -> `VibeTransport` -> `App`, with `VibeDirect` (WebRTC, the direct connection) and `VibeConversation` (the conversation model, shared with `mac/`) between the last two.
- `shared/`: `protocol.md` (the wire spec, read from source and corrected by live runs), golden vectors, and the tools that run tests and hosts in a sandbox.
- `docs/`: decision records and the verified / not-verified state of each part. Read the relevant one before changing an area. `docs/roadmap.md` is the plan: what is being built, in which order, and what is done.
- `gitbook/` and `host/README.md`: still upstream text, to be rewritten; do not treat them as accurate.

npm workspaces: `host`, `web`, `gitbook`, `desktop`. `ios/` is Swift packages plus an Xcode project.

## Session workflow (all models & agents)

`AGENTS.md` is a symlink to this file (`CLAUDE.md`) so Claude Code, Codex, Antigravity/Gemini, and other agents all load the same instructions automatically.

- **Before making changes**: read this file and the relevant progress/status doc under `docs/` (`docs/ios-app.md` for iOS, `docs/mac-app.md` for macOS, `docs/backend-selfhost.md` for backend, `shared/protocol.md` for wire protocol).
- **Before finishing a task**: record the completed changes and what was verified vs. not verified (exact commands/counts) in the relevant progress doc (`docs/ios-app.md`, `docs/mac-app.md`, etc.), and regenerate `MODIFICATIONS.md` whenever upstream-derived files (`host/`, `web/`, `desktop/`) were modified.

## Never run the host unsandboxed

A host started with plain `npm run host:dev` or `node host/index.js` acts on the real machine:

- It finds other tools through the real home directory (`~/.claude`, `~/.codex`, `~/.cursor`, `~/.config/opencode`). `VIBE9_HOME` only moves its own state dir, so `HOME` must point at a temp dir too.
- Its CLI start path (`host/cli/index.js start|ui|tui`) runs `lsof ... -sTCP:LISTEN | xargs kill -9` on **port 2308, which is hard-coded** (`SERVER_PORT` in `host/lib/constants.js`): `PORT`, `VIBE9_LOCAL_API_PORT` and a temp `HOME` do not move it. Starting the CLI anywhere, even in a temp HOME, kills the real host that listens on 2308 (it happened on 2026-11-20). Check `lsof -nP -iTCP:2308 -sTCP:LISTEN` first, and never start the CLI for a sandbox test. Only `node host/index.js` (the server alone) honours `PORT`.
- Its default backend is `https://9vibe.cc`, and it opens a `cloudflared` quick tunnel unless remote access is off in its settings.
- The development machine may also run a real upstream 9remote install (port 2208, `~/.9remote`). Never kill or reconfigure it.

Use the sandbox tools below (they start `host/index.js`, never the CLI). For a manual run of the server alone:

```sh
T=$(mktemp -d)
export HOME=$T VIBE9_HOME=$T/.9vibe VIBE9_WORKER_URL=http://127.0.0.1:9 PORT=2399
```

Writing into other tools' configs is off by default (`VIBE9_AUTO_INTEGRATIONS=1` opts in); self-update is off by default (`VIBE9_AUTO_UPDATE=1`). Keep both defaults.

## Commands

Run from the repo root.

```sh
# Install: dependency install scripts are deliberately not run
npm install --ignore-scripts --no-audit --no-fund
npm rebuild node-datachannel            # the one script that is needed (WebRTC binary)

# Host / web tests: sandboxed runner, one temp HOME per test file, e2e files skipped
node shared/tools/run-tests.mjs . host
node shared/tools/run-tests.mjs . web
node shared/tools/run-tests.mjs . host --only sealedTail      # one test file (substring match)
#   flags: --out results.json  --timeout 90  --files a.test.mjs,b.test.mjs  --include-e2e
# A pure test can also run directly:
#   (cd host && node test/sealedTail.test.mjs)
#   (cd web  && node --import ./test/loader-alias.mjs test/tailSealInterop.test.mjs)

# Self-hosted backend (no Cloudflare): the web/app/api routes on SQLite, docs/backend-selfhost.md
node backend/test/backend.test.mjs && node backend/test/hardening.test.mjs

npx eslint .                            # eslint-config-next; there is no other lint step

# Android (docs/android-app.md); JDK = Android Studio's bundled JBR
(cd android && JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home" ./gradlew :protocol:test :transport:test :app:testDebugUnitTest)
(cd android && JAVA_HOME=... ./gradlew :app:assembleDebug)          # AGP 9: Android Studio 2024.3 cannot open it, build here
node shared/tools/run-with-host.mjs --backend -- sh -c 'cd android && ./gradlew :transport:test'   # live tests (export JAVA_HOME first)

# Swift packages (macOS host)
(cd mac/MacCore && swift test)                                   # the Mac app's logic (see docs/mac-app.md)
(cd host/native/desktop-stream && swift build -c release && swift test)   # the macOS capture program for remote desktop video
(cd ios/VibeProtocol && swift test)
(cd ios/VibeTransport && swift test)                             # live-host tests skip
(cd ios/VibeConversation && swift test)                          # the conversation model of the iOS AND the Mac app
(cd mac/WorkbenchCore && swift test)                             # the Mac workbench's logic; live-host tests skip
(cd ios/VibeTransport && swift test --filter OutputSequencerTests)   # one test class

# Anything that needs a real host: starts one in a sandbox, exports VIBE_HOST_URL, VIBE_HEAD,
# VIBE_TAIL, VIBE_HOST_X25519, VIBE_HOST_ED25519, VIBE_WORKDIR, runs the command, tears down.
# --backend adds the self-hosted backend (VIBE_BACKEND_URL; VIBE9_SANDBOX_STUB=1 picks the in-memory stand-in) so pairing tests run.
node shared/tools/run-with-host.mjs --backend -- sh -c 'cd ios/VibeTransport && swift test'
node shared/tools/run-with-host.mjs --backend -- sh -c 'cd ios/VibeDirect && swift test'     # the direct connection
node shared/tools/sandbox-host.mjs      # keep a sandboxed host running instead
node shared/tools/sandbox-cleanup.test.mjs   # the sandbox can remove a host that does not answer signals (port 2396)

# Node-client interop run against a sandboxed host (41 checks, incl. the pairing check agreeing across Swift and the host)
(cd ios/VibeProtocol && swift build)
node shared/tools/e2e-sandbox.mjs --swift-cli ios/VibeProtocol/.build/debug/vibe-protocol-cli

# iOS app tests (simulator). Several runtimes are installed, so always select a device by id.
xcodebuild -project ios/App/9Vibe.xcodeproj -scheme VibeApp -showdestinations -skipPackagePluginValidation
xcodebuild test -project ios/App/9Vibe.xcodeproj -scheme VibeApp \
  -destination 'platform=iOS Simulator,id=<ID>' -skipPackagePluginValidation
```

The full UI-test invocation (it needs the `VIBE_*` values forwarded as `TEST_RUNNER_VIBE_*`) and `shared/tools/app-on-simulator.sh` (app against a real sandboxed host, with screenshots) are in `docs/ios-app.md`. Native-module notes and skipped install scripts are in `docs/dev-setup.md`.

Upstream workflow scripts in the root `package.json` (`host:dev`, `web:dev`, `dev:local`, `pc:dev`, `host:build`, `web:deploy`, `pc:build`) still exist. The dev ones start an unsandboxed host; the build ones need install scripts that were skipped (`esbuild`, `workerd`), and `desktop/` needs Rust.

### Test baseline

Host and web suites are not all green, and were not upstream either: `docs/dev-setup.md` item 5 lists the known-red files (on 2026-12-04 host 122 of 144 files pass, web 80 of 83; the list is in `docs/host-real.md`, section 2026-12-04). A red file outside that list is a regression.

### iOS build notes

- `ios/App/project.yml` is the source of truth; `9Vibe.xcodeproj` is generated by XcodeGen 2.46.0 and committed. Edit the yml and regenerate (command in `docs/ios-app.md`).
- Third-party Swift packages are pinned exactly in `ios/App/9Vibe.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. An app build rewrites `ios/VibeTransport/Package.resolved`; restore it before committing.
- `-skipPackagePluginValidation` is needed for SwiftTerm's build plugin. SwiftTerm also needs Apple's Metal Toolchain component.
- Keychain tests need a code-signed build (ad hoc is enough), so do not pass `CODE_SIGNING_ALLOWED=NO` for them.
- **Mandatory iOS pre-release gate**: Before every TestFlight / App Store release, run `VibeAppTests` AND install/launch/visually verify the build on all three installed **iOS 27** simulators — **iPhone** (e.g. `iPhone 18 Pro`), **iPad** (e.g. `iPad Pro 13-inch (M5)`), and **iPhone Duo** (`iPhone Duo`). Only archive and upload after all three pass cleanly. Always archive WITH real code signing (`-allowProvisioningUpdates` + ASC API key, never `CODE_SIGNING_ALLOWED=NO`) so `App.entitlements` (including `com.apple.developer.applesignin`) is embedded in the signed binary.
- New files under `ios/App/Sources` or `ios/App/Tests` are not in the committed `.xcodeproj` until it is regenerated with XcodeGen (build 2.46.0 as in `docs/ios-app.md`, then check the workspace `Package.resolved` is unchanged). New files inside a Swift package need nothing. If the app build says a type from a package "cannot be found in scope" although the package compiled it, the module copy in DerivedData `Build/Products` is stale: `xcodebuild clean` once.

## Architecture

### One protocol, four implementations

`host/transport/`, `web/shared/transport/`, `ios/VibeProtocol` + `ios/VibeTransport` and `android/protocol` + `android/transport` implement the same wire protocol (the Android one without the RTC codec, which the native clients do not use). A change to framing, codec, handshake fields or any brand-bearing string (`9vibe-tail-seal-v1`, `9vibe-session-v1`, header `x-9vibe-session`) has to land on all of them, in `shared/protocol.md`, and in the golden vectors:

```sh
node shared/tools/gen-vectors.mjs <repoRoot> <scratchDir>
```

`apikeys.json` and `pairing.json` get fresh random rows on every run, so generate into a scratch dir and copy only the file you meant to change. `shared/vectors/9vibe/` is what Swift must match; `shared/vectors/upstream/` is the regression baseline with upstream's strings. The Swift tests read the vectors straight from `shared/vectors`.

### Connections and carriers

A connection is a device's presence on the host, not a socket. Two carriers sit under it: **WS** (Socket.IO v4, reaching the host through the tunnel) and **RTC** (WebRTC DataChannels; `node-datachannel` on the host). `ProtocolManager` routes each channel (`control`, `binary`, `file`, `mobile`, `browser`) to the preferred carrier: control prefers WS, bulk data prefers RTC. `codec.js` has a JSON envelope (v1) and a binary envelope with fragmentation (v2) for the RTC carrier. Remote desktop is HEVC/H.264 packets over the WebSocket where host and client can (macOS host, native client), else image tiles (WebP/JPEG); both with ack-window flow control, neither a WebRTC video track.

Beside these, a native client can open a **direct connection** past the relay (`host/transport/directLink.js`, `ios/VibeDirect`, `shared/protocol.md` 1b): DataChannels as byte streams below an ordinary second Socket.IO connection, with the same proof and admission. Only the iOS remote desktop uses it so far. Its streams reach `/socket.io/` upgrades only and never count as local; keep both.

### Keys, pairing, admission

- Session key `sk-{machineId8}-{rand8}-{rand8}`: the first two segments are the **HEAD** (routing id, known to the backend), the third is the **TAIL** (device secret, never sent to the backend).
- The client seals the TAIL to the host's X25519 key (`host/lib/tailSeal.js`) so the tunnel path cannot read it. Host identity is Ed25519 + X25519 in `hostKey.json`; `fp2` is a 2-character fingerprint over both public keys.
- One-time pairing code = `tempKey(6) + tail(2) + check(2)` (the check, called `fp2` in code, is an HMAC of the host keys keyed with the tail, so the backend, which knows the public keys but not the tail, cannot grind a passing substitute; never send either to the backend and never log them; the web client keeps the tail in browser storage by design). The backend mints only the tempKey. The iOS app refuses backend-returned host keys that do not match the check, then pins both keys (`docs/pairing-decision.md`). A wrong tail burns the code. The web client does the same for 10-character codes (`web/shared/transport/lib/connectTrust.js`); an 8-character code or a host never paired with one is still trust-on-first-use there.
- Admission is two gates in order: proof of the TAIL, then approval by the person at the host (`host/lib/deviceAuth.js`, `host/transport/admissionFlow.js`, `host/transport/server.js`). Over WS the tail must be in the Socket.IO handshake `auth`; a native client is never given the loopback fast path.

### Host

- `host/cli/index.js` dispatches by argv into `cli/modes/` (tui, ui, tray, auto, headless, background). `cli/core/` is lifecycle and the local API; `cli/tunnel/` manages `cloudflared`; headless commands drive an already-running server through the local API.
- `host/features/<name>/`: each feature registers handlers through its `*Socket.js`. `terminal/` keeps PTYs in a separate daemon over a unix socket so sessions survive host restarts, and numbers output with a contiguous `seq` (clients fill gaps with `requestGap`, check with `peekSeq`). `remote/` does dirty-tile capture with per-OS adapters (tunables in `REMOTE_CONFIG.js`), and on macOS hardware video through the Swift program `host/native/desktop-stream` for native clients (`remote/video/`, `shared/protocol.md` 11a-2), with tiles as the fallback. `fileExplorer/pathGuard.js` is a denylist (a few secret folders), not a jail; `getFileTree`, `searchFiles` and `watchDir` skip it (`shared/protocol.md` section 10). `mobile/` is Android mirroring through scrcpy; there is no iOS Simulator streaming.
- `host/lib/constants.js` and `host/cli/config.js` hold the defaults that matter for isolation (port, state dir, package name, worker URL). `host/lib/integrations.js` gates writes into other tools' configs.
- `host/ui/` is the host's own Vite/React UI.

### Web

- `web/app/api/` is the backend (Worker + D1): `session/*`, `temp-key/*`, `connect`, `webrtc/turn-credentials`. `web/hotRoutes.js` and `web/durable-objects/SignalingDO.js` are injected into the OpenNext build by `web/scripts/inject*.mjs`. Schema changes go in `web/migrations/NNN_*.sql`.
- `web/features/<domain>/` mirrors the host features; `web/shared/` holds Zustand stores, transport, i18n, theme and UI components.
- `backend/` is the self-hosted version of that backend (the same routes on SQLite, deployed at https://9vibe.cc; `docs/backend-selfhost.md`). `shared/tools/backend-stub.mjs` is an older in-memory stand-in that imports the real validators from `web/shared/utils`, so changing those changes the stub.

### iOS

- `VibeProtocol`: pure Swift + CryptoKit. Tail seal, fp2, codec v1/v2 and reassembly, pairing-code parsing. No network, no UI. Also builds `vibe-protocol-cli` for interop runs.
- `VibeTransport`: `HostConnection` (connect, seal, wait for approval, admitted), `TerminalSession`, `RemoteFiles` (read-only file browsing; it asks for the CURRENT connection on every call because the app replaces its `HostConnection` on each reconnect), `OutputSequencer`, `PairingFlow`, `BackendClient`. Only `SocketIOWire.swift` imports socket.io-client-swift; everything else talks to the `WireSocket` protocol. `HostEndpoint` (url, path, headers, compress) is where a relay gets swapped in. Reasons and risks: `docs/transport-decision.md`, `docs/relay-notes.md`.
- `VibeDirect`: the only package that imports WebRTC. `WebRTCLink` (offer over the relay, signature check against the pinned host key), `LocalBridge` (loopback door for the socket library). `DirectRoute` in `VibeTransport` decides when to connect, retry and let go.
- `VibeConversation`: one session shown as a conversation, for iPhone, iPad and Mac (`ConversationModel`): structured `ai:*` events or the polled transcript, sending, models and providers, rewind, paging. The apps give it a `ConversationHost` and a `ConversationStyle`; a change here is a change of both apps. `VibeAppTests` must not link it (a second copy of `VibeTransport`).
- `App`: SwiftUI, profiles on disk, TAIL in the Keychain, `HostSession` (reconnect back-off, foreground probe and catch-up), SwiftTerm terminal. `DevLaunch.swift` reads `VIBE_DEV_*` in Debug builds only.

## Conventions

Upstream-derived code (`host/`, `web/`, `desktop/`):

- JavaScript only, ES modules, no TypeScript. camelCase for functions, variables, files, folders and DB columns.
- Constants live in each module's `constants.js` / `config.js`, not inline.
- Double-quoted strings; early return over nesting; no error-swallowing try/catch; validate input only at trust boundaries (API and socket handlers).
- Comments in English, one line, only where the code is not obvious.
- i18n: do not hand-edit locale files (`web/shared/i18n/locales/`, `host/ui/src/i18n/locales/`, 23 locales). Add keys with `node web/shared/i18n/insertKeys.mjs <data.json>` where the JSON is `{anchor, translations:{<locale>:{key:val}}}`. The iOS and Mac apps have their own `Localizable.xcstrings` (keys are the English text), and a language picked in the app applies at once (`ios/App/Sources/Model/AppLanguage.swift`, shared by both). In app code write `String(appLocalized: "...")`, never `String(localized:)` (that one keeps the language the app started in); SwiftUI string-literal keys (`Text("...")`, `Button("...")`) are fine. A new hosting root (window, panel, `NSHostingView`, `UIHostingController`) needs `.appLanguage()`. Add every new key to the catalog in all its languages: `node shared/tools/xcstrings.mjs missing|apply|check` (it rejects a translation whose `%@`/`%lld` differ from the key's).

Derivative-work rules:

- `MODIFICATIONS.md` is the Apache-2.0 section 4(b) notice listing every file that differs from the baseline. Regenerate it after changing upstream-derived files: `node shared/tools/gen-modifications.mjs <baselineRoot> <repoRoot>`.
- No upstream brand in code paths; check with `node shared/tools/scan-brand.mjs <repoRoot>`. `9router` (a third-party provider id) is kept on purpose. Env prefix is `VIBE9_*`, state dir `~/.9vibe`.
- Placeholder hosts use `9vibe.invalid`. Never default anything to `9vibe.com` (owned by someone else). The GitHub owner slot `github.com/9vibe.invalid/9vibe` is a deliberate placeholder.
- `PACKAGE_NAME` in `host/lib/constants.js` is still `9vibe`, but the npm name we own is `9vibe-app`; change it before auto-update is ever enabled.
- Nothing is copied from closed-source apps (`docs/legal.md`).

Docs: `docs/ios-app.md` separates what was verified (and by which run) from what was not. Keep that split honest when adding features, and correct `shared/protocol.md` when a live run contradicts it.

## Security-sensitive areas

Do not weaken a check in: `host/features/fileExplorer/pathGuard.js`, device admission and approval (`host/transport/server.js`, `admissionFlow.js`, `host/lib/deviceAuth.js`, `deviceApproval.js`), tail sealing and the pairing code (`host/lib/tailSeal.js`, `pairingCode.js`, the Swift `PairingFlow`), CORS and origin guards, session-mutation signatures (`web/shared/utils/sessionMutationAuth.js`), and the self-update path (`host/cli/utils/updateChecker.js`). Worker secrets never go into `wrangler.toml`. The Tauri updater private key lives outside the repo (`docs/release-signing.md`).
