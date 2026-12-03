# Local dev setup (as done 2026-11-13, macOS arm64, Node 26.13, npm 11.20)

## Install
From the repo root, one install for all workspaces (`host`, `web`, `gitbook`, `desktop`):

```sh
npm install --ignore-scripts --no-audit --no-fund
npm rebuild node-datachannel        # only this package's own script (downloads its prebuilt binary)
```

Result: 1453 packages, 1.4 GB in `node_modules`, ~28 s. `--ignore-scripts` is deliberate: dependencies do not get to run code at install time. Nothing outside the repo is touched.

### Native modules (host)
| Module | State after install | Note |
|---|---|---|
| `node-pty` | loads | ships prebuilds incl. darwin-arm64 |
| `@hurdlegroup/robotjs` | loads | prebuild `darwin-x64+arm64` |
| `sharp` | loads | via `@img/sharp-darwin-arm64` |
| `node-screenshots` | loads | |
| `node-datachannel` | **needed `npm rebuild node-datachannel`** | its install script downloads a binary (`prebuild-install`) from the package's GitHub releases; without it WebRTC cannot start |

### Install scripts still skipped (17 packages)
`bufferutil`, `utf-8-validate` (optional `ws` speedups), `koffi`, `@julusian/jpeg-turbo` (Windows JPEG path), `xxhash-addon`, `protobufjs`, `esbuild` (several versions; needed for builds), `workerd` (Cloudflare local runtime, web dev), `sharp` extras. Approve per package only when something actually needs it: `npm install-scripts approve <pkg>`. `esbuild` and `workerd` will be needed for `host:build` and `web` dev/deploy.

## iOS protocol package (`ios/VibeProtocol`)
Pure Swift + CryptoKit: tail sealing, host fingerprint (fp2), wire codec v1/v2, fragmentation and reassembly, order-preserving JSON. No UI, no network.
```sh
cd ios/VibeProtocol
swift test                                   # macOS host, ~5 s
xcodebuild -scheme VibeProtocol -destination 'generic/platform=iOS' build
# iOS simulator: two runtimes are installed (18.3 and 26.2), so a name like "iPhone 16" is ambiguous; use an id:
xcodebuild -showdestinations -scheme VibeProtocol | grep "OS:26.2" | grep iPhone
xcodebuild test -scheme VibeProtocol -destination 'platform=iOS Simulator,id=<ID>'
```
The tests read `shared/vectors/{9vibe,upstream}/*.json` straight from the repo (no copies). Regenerate with `node shared/tools/gen-vectors.mjs <implRoot> <outDir>` after any change to the Node codec or the brand strings. 45 tests, passing on macOS (2026-11-15); the earlier 29 also passed on an iOS 26.2 simulator (2026-11-14) and the library builds for iOS devices (arm64). `apikeys.json` and `pairing.json` contain freshly random rows on every generation: regenerate into a scratch directory and copy only the file you mean to change, or the diff is pure noise.

## iOS transport package (`ios/VibeTransport`) and live-host runs
```sh
cd ios/VibeTransport && swift test                    # offline: 14 sequencer tests, the 6 live tests skip
# against a real host in a sandbox (temp HOME, remote off, auto-deleted afterwards):
node shared/tools/run-with-host.mjs -- sh -c 'cd ios/VibeTransport && swift test --filter LiveHostTests'
# iOS simulator (pick an iOS 26.2 iPhone id from `xcodebuild -scheme VibeTransport -showdestinations`):
node shared/tools/run-with-host.mjs -- sh -c 'cd ios/VibeTransport && \
  TEST_RUNNER_VIBE_HOST_URL="$VIBE_HOST_URL" TEST_RUNNER_VIBE_HEAD="$VIBE_HEAD" TEST_RUNNER_VIBE_TAIL="$VIBE_TAIL" \
  TEST_RUNNER_VIBE_HOST_X25519="$VIBE_HOST_X25519" TEST_RUNNER_VIBE_WORKDIR="$VIBE_WORKDIR" \
  xcodebuild test -scheme VibeTransport -destination "platform=iOS Simulator,id=<ID>"'
```
`run-with-host.mjs -- <cmd>` starts the sandboxed host, exports `VIBE_HOST_URL`, `VIBE_HEAD`, `VIBE_TAIL`, `VIBE_HOST_X25519`, `VIBE_HOST_ED25519`, `VIBE_WORKDIR`, runs the command, then tears everything down and reports whether the real home changed. `sandbox-host.mjs` keeps a sandboxed host running instead. The sandbox code is shared in `shared/tools/lib/sandbox.mjs`. Why socket.io-client-swift: `docs/transport-decision.md`.

## Things to know
1. **`package-lock.json` is git-ignored** (inherited upstream `.gitignore` line). Installs are therefore not reproducible: every fresh install resolves the newest versions inside each `^` range. Recommended: stop ignoring it and commit it (885 KB), then use `npm ci`. Not done yet (owner decision).
2. `gitbook/package.json` is still named `9remote-docs` (docs phase; `npm ls` shows it). Rename together with the rest of `gitbook/`.
3. Always run with isolation until a real backend exists. **`VIBE9_HOME` alone is not enough**: the host also looks up other tools by real home directory (`~/.claude`, `~/.codex`, `~/.cursor`, `~/.config/opencode`), so point `HOME` at a temp dir too:
   ```sh
   T=$(mktemp -d)
   export HOME=$T VIBE9_HOME=$T/.9vibe                # nothing lands in the real home
   export VIBE9_WORKER_URL=http://127.0.0.1:9         # dead loopback port, never https://9vibe.cc
   export PORT=2399                                   # or leave the default 2308
   ```
   **Default port is 2308** (upstream's host uses 2208; a real 9remote on the same machine keeps working). Reason it matters: the CLI start path runs `lsof -ti:<port> | xargs kill -9`, i.e. it kills whatever listens on that port.
   **Automatic edits of other tools' configs are off** (hook entries, MCP entries, Codex trust hashes). Opt in with `VIBE9_AUTO_INTEGRATIONS=1` or `{"autoIntegrations": true}` in `settings.json`; `VIBE9_AUTO_INTEGRATIONS=0` forces off. A single tool's hook can still be enabled from the UI.
4. Running the host also spawns a `cloudflared` quick tunnel (contacts `trycloudflare.com`) unless remote access is switched off in its settings. Decide that before the first run.
5. **Sandboxed test runner** (use this instead of running test files by hand): `node shared/tools/run-tests.mjs <root> <host|web> [--only substr] [--out results.json] [--include-e2e]`. Each test file gets a fresh temp `HOME`/`VIBE9_HOME`, a minimal environment (no API keys or tokens are inherited), a dead worker URL and a timeout; its process tree is killed afterwards. Tests with `e2e` in the name start real `claude`/`codex`/`pi` CLIs and are skipped unless `--include-e2e` is given. Compare against a baseline with `git worktree add --detach /tmp/base <commit>` (+ symlink `node_modules`).
   **Test baseline (2026-11-14, measured with that runner, Node 26.13, macOS arm64).** host: 100 of 121 files pass (13 `e2e` files skipped); web: 77 of 80 (3 skipped). All remaining failures were also run against an untouched copy of upstream commit `29ff890` under the same rules: **20 of the 21 failing host files fail identically there; the 21st (`browserHostFeature`) is flaky on both** (upstream failed 3 of 3 retries, ours 2 of 3). No file passes upstream and fails here. Causes seen: tests that start a real `opencode` server or browser, `host/proxy/index.js` that upstream does not publish (`proxySession`), a stale `originGuard` expectation, Node 26 differences, and timeouts. web failures (`browserPane`, `dragResize`, `wsZombieResume`) are identical on both. Use this as the "known red" list; any NEW red is ours.
   **Update 2026-12-04** (`d0dfd32`, same runner and machine): host 122 of 144 files pass, web 80 of 83. The 21 host files that fail on that commit are listed in `docs/host-real.md`, section 2026-12-04; that is the current known-red list, and `browserHostFeature` is still flaky. Web is the same three.
   Runner gotcha fixed: do not override `VIBE9_HOME` per test; many tests write fixtures to `$HOME/.9vibe/...` after setting their own `HOME`, and overriding the state dir made `admissionGate` think no key existed and admit everyone (a false failure).
6. Tests run without network: `node test/<name>.test.mjs` in `host/`, `node --import ./test/loader-alias.mjs test/<name>.test.mjs` in `web/` (`loader-alias` needs `web/` as cwd). Passing so far: web `tailSealInterop`, `turnKeys`, `hotRoutes`, `localAgentOrigin`, `desktopReleases`, `connect-order`; host `sealedTail`, `sealedAdmission`, `routerOrigin`. Known upstream failure: host `originGuard` (stale test: it expects `http://127.0.0.1:3000`, the allow-list holds port 2200, `WEB_DEV_PORT`).
