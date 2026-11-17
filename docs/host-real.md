# Running the host for real on your Mac

`shared/tools/host-real.sh` starts the 9Vibe host on your own machine with your real home directory, so the terminal on the phone is your own shell (your `claude`, your files). It is not a sandbox: anything you can do at this Mac, an approved phone can do. Run it yourself, in a Terminal window.

```sh
cd ~/remotecoding/9vibe
shared/tools/host-real.sh           # start: terminal menu with a QR code and a 10-character one-time key (30 minutes)
shared/tools/host-real.sh status    # what of ours is running
shared/tools/host-real.sh stop      # stop the host, Vite, its Chrome, and last the terminal daemon (closes every phone terminal)
```

## Pairing a phone

1. Start it. The screen shows a QR code and `One-Time Key  XXXXXXXXXX  (expires in 30m)`.
2. In the iOS app: add a computer, backend `9vibe.cc`, type the key (or scan the QR).
3. Back in the Terminal window the host asks whether to allow the device, with its id and address. Answer yes only if it is your phone.
4. The phone gets a long-term key; next time it connects without a code. Devices are managed in the menu under Manage Devices. Auto-approve is off unless someone turned it on there; the script warns at start if it is on. Keep it off.

Quitting the menu (or Ctrl-C) stops the host but leaves the terminal daemon running on purpose: the next start reattaches and open terminals come back. `stop` is what ends them.

## The web page on port 2308

`http://localhost:2308` redirects to `/workspace`, which answers `{"error":"Not found"}` in a source checkout: the web workspace (Next.js, `web/`) is only there after `node scripts/buildWebStatic.mjs`, which writes `web/out` (the host serves it from there). Use the older host dashboard instead: **`http://localhost:2308/logs`** (devices, approvals, logs). Approvals also appear in the Terminal window.

Building the workspace fails today (2026-11-18): `web/scripts/patchIos15Regex.mjs` (upstream's, for iOS 15 Safari) expects `mdast-util-gfm-autolink-literal` 2.0.1, our lockfile has 2.1.0 (upstream never committed a lockfile), and in 2.1.0 the word-boundary check lives only in the lookbehinds the patch removes, so it cannot simply be re-pointed. An npm `overrides` pin to 2.0.1 did not take (npm kept 2.1.0, then dropped the package when its lock entry was removed); reverted. Open item.

## What it sets, and why

- Your real `HOME`, state in `~/.9vibe` (`VIBE9_HOME` fixed to it).
- `VIBE9_TUNNEL=relay`, `VIBE9_WORKER_URL=https://9vibe.cc`: the phone reaches the Mac through our relay in Hong Kong; no cloudflared.
- `VIBE9_BIND_HOST=127.0.0.1`: nothing on your Wi-Fi can reach port 2308 directly.
- `VIBE9_AUTO_INTEGRATIONS=0`: never writes into `~/.claude`, `~/.codex` or other tools' configs on its own.
- `VIBE9_AUTO_UPDATE=0`: no self-update.
- `VIBE9_ENV=development`: needed because a source checkout has no built UI (the host UI is served by Vite on 5173). Side effects: debug lines in `~/.9vibe/logs/agent.log`, and a Chrome started by the browser feature is left running when the host stops.

## What it refuses, and what it never touches

- Refuses without a Terminal window (approvals happen at the keyboard), when the host itself (CLI, server, Vite) is already running, when `~/.9vibe/.env` or `host/.env` exists (either would fill in variables over the choices above), and when something else listens on port 2308 or 5173 (the host kills the listener of 2308 at start; the script names it instead). A browser tab still connected to `localhost:2308` (the menu's Open Web UI) does not block a start: the host kills listeners only.
- Removes `~/.9vibe/pids/agent.pid`, `pids/cloudflared.pid` and the legacy `cloudflared.pid` when they do not name one of its processes (the host signals that pid at start without checking).
- Clears inherited variables that would move things or change the machine id (`VIBE9_SIGNALING_DO_URL`, `VIBE9_BROWSER_PROFILES_DIR`, `MACHINE_ID_SALT`, `NODE_OPTIONS`, ...).
- Picks its processes by exact script path, the node ones also by `HOME` in their environment (with or without a trailing slash), Chrome only when the program is Chrome and its profile is under `~/.9vibe/browser-profiles/`: upstream 9remote (`~/.9remote`, port 2208, its cloudflared), sandboxed test hosts from this checkout, and editors or shells that mention the repo are not stopped. Known limits: paths with spaces, node started with extra flags, and a process that fakes `HOME=` inside another environment variable.
- `stop` stops everything else first and reports `NOT stopped` with any survivor; the daemon goes last. Run from a phone terminal, it says so and stops the daemon in the background (that terminal closes), so confirm with `status` from the Mac.
- Do not run it together with `shared/tools/phone-test-host.mjs`: both use port 2308.

## Verified (2026-11-17/18, in a temp HOME under a pseudo-terminal)

- Start reached the menu with QR and a 30-minute key; relay control leg up; 2308 on 127.0.0.1 only.
- `status` and `stop` with a different HOME saw and touched nothing; `stop` with the right HOME stopped CLI, server, daemon and Vite.
- After an ordinary quit (TERM to the CLI) only the daemon was left, a new start was accepted and reused the same daemon; HOME with and without a trailing slash found the same processes.
- Refused: a second start while the host ran, a start without a terminal, a start while something listened on 2308. Not refused (2026-11-18): a start while another process only held a client connection to 2308.
- Survived: a shell mentioning the repo path, a shell carrying `--user-data-dir=<state>/browser-profiles/x`, a sandboxed host on 2396, upstream 9remote. A stale `agent.pid` naming an unrelated process was removed and that process survived.
- `stop` launched as a child of a stand-in daemon (a node process at the daemon path) printed the warning and the daemon got SIGTERM.

Not verified: a run with the real HOME (that is the point of the script, and the owner's call), approval at the keyboard with a real phone, `stop` from a real phone terminal, a real browser-feature Chrome, Linux.
