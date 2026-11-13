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
The tests read `shared/vectors/{9vibe,upstream}/*.json` straight from the repo (no copies). Regenerate with `node shared/tools/gen-vectors.mjs <implRoot> <outDir>` after any change to the Node codec or the brand strings. 29 tests, passing on macOS, and on an iOS 26.2 simulator (2026-11-14); the library also builds for iOS devices (arm64).

## Things to know
1. **`package-lock.json` is git-ignored** (inherited upstream `.gitignore` line). Installs are therefore not reproducible: every fresh install resolves the newest versions inside each `^` range. Recommended: stop ignoring it and commit it (885 KB), then use `npm ci`. Not done yet (owner decision).
2. `gitbook/package.json` is still named `9remote-docs` (docs phase; `npm ls` shows it). Rename together with the rest of `gitbook/`.
3. Always run with isolation until a real backend exists:
   ```sh
   export VIBE9_HOME=$(mktemp -d)                   # state dir, keeps ~/.9vibe untouched
   export VIBE9_WORKER_URL=http://127.0.0.1:<port>  # loopback stub, never https://9vibe.cc
   ```
4. Running the host also spawns a `cloudflared` quick tunnel (contacts `trycloudflare.com`) unless remote access is switched off in its settings. Decide that before the first run.
5. Tests run without network: `node test/<name>.test.mjs` in `host/`, `node --import ./test/loader-alias.mjs test/<name>.test.mjs` in `web/` (`loader-alias` needs `web/` as cwd). Passing so far: web `tailSealInterop`, `turnKeys`, `hotRoutes`, `localAgentOrigin`, `desktopReleases`, `connect-order`; host `sealedTail`, `sealedAdmission`, `routerOrigin`. Known upstream failure: host `originGuard` (stale test, see `docs/debrand-decisions.md` 3b).
