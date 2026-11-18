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

## Remote desktop capture on macOS (2026-11-19)

**Finding.** On macOS 26.6.2 (Apple Silicon, built-in 3456x2234 display, a 4K external attached for part of the session) `Monitor.captureImage()` and `captureImageSync()` from `node-screenshots` 0.2.8 (the latest npm version) take 30.0 s per call (30046, 30049, 30060 ms in this session; 30053 and 30015 ms earlier), with Screen Recording granted and real pixels returned. `/usr/sbin/screencapture` takes 0.09-0.11 s for the same screen. A host built on `node-screenshots` therefore sends one frame per 30 s. Monitor enumeration (`Monitor.all()`, 1.2 ms) is fast and unchanged. The cause inside node-screenshots / xcap was not investigated; it is only measured.

**Fix.** `host/features/remote/adapters/macScreencapture.js` (capture) and `macFrameStore.js` (RAM disk), called from `captureFull` in `captureAdapter.js` on darwin:
- Runs `/usr/sbin/screencapture -x -r -t tiff -D <n> <file>` through `execFile` with an argument array (no shell; nothing from the client is part of the command; `-C` is not passed so the cursor is not captured; `-x` no sound).
- **Not a pipe.** `screencapture` cannot write to a pipe on this macOS (`-`, `/dev/stdout` and `/dev/fd/1` all fail with "cannot write file to intended destination"; `-` creates a file named `-`), so the frame has to be a file.
- **Where the file lives: a private RAM disk.** An uncompressed 3456x2234 TIFF is 31 MB. Written to the SSD it measured 29.7 MB of disk traffic per capture (`iostat`, 20 captures: 594 MB; PNG 4.3 MB per capture, JPG 1.2 MB), which at the 8-10 captures per second of an active screen is about 250 MB/s, 5 GB in one 22 s stream (measured). So the host creates a 256 MB RAM disk on the first capture (`hdiutil attach -nomount ram://...`, `newfs_hfs`, `mount -t hfs -o nobrowse` on a `mkdtemp` directory named `vibe9-ram-<pid>-xxxxxx`, mode 0700, owned by the user, hidden from Finder; no root needed, no Finder volume) and writes one frame file per display into it, deleted in a `finally` after every capture (success, error, timeout). The RAM disk is force-unmounted and detached by an `exit` handler; one left behind by a host that was killed is detached by the next host (mount point whose pid is gone and which belongs to this user). Measured with the RAM disk: 0.2 MB of disk traffic for the 4 captures of the smoke run, and about 140 MB for two 20 s streams on an active screen (machine background traffic is about 0.5 MB/s). If the RAM disk cannot be made, one log line is written and frames go through the disk instead as PNG (`diskImageFormat`) in a fresh `mkdtemp` directory (0700) per capture, removed in a `finally`.
- Format (3456x2234, this Mac, capture + read + decode to raw RGBA with sharp, 4 runs each): TIFF 100-113 ms total (capture ~95, decode ~10); JPG 116-124 ms (lossy, not chosen: it is no faster and loses text sharpness); PNG 395-413 ms (capture ~330 + decode ~80; a later run measured capture ~165 ms); BMP is not readable by sharp.
- Display: `-D 1` is the main display. A monitor maps to `-D <n>` when it is the primary (n = 1), or when it is not the primary, no other display has the same pixel size, and n is its position in `Monitor.all()` plus one. After the capture the image size must equal `width*scaleFactor x height*scaleFactor` of the monitor (what `TileManager` computes), checked by every caller (also one that shared another caller's capture); a mismatch marks that display as unmappable and it stays on `node-screenshots`. Screen size, tile size and tile count in `screen-dimensions` are identical to the old path (3456x2234, tile 278, 117 tiles, the same numbers in every probe run).
- Robustness: 5 s timeout, SIGKILL on timeout (and a 1 s grace so an unkillable child cannot hang the call); one `screencapture` per display at a time (callers arriving meanwhile share one follow-up run); on failure, timeout, empty or inconsistent image, or a throwing monitor lookup, the same call falls back once to `node-screenshots`; after 3 consecutive failures `screencapture` is no longer tried (one log line, until the host restarts: there is no cool-down re-probe, so a sleeping display or a Screen Recording prompt that outlasts 5 s can switch the fast path off for the rest of the run, and then the host is back to 30 s per frame). Logs carry error codes only, never a path. Settings are in `REMOTE_CONFIG.pipeline.macCaptureBackend` / `macCapture`; `VIBE9_MAC_CAPTURE=nodescreenshots` forces the old path (the sandbox passes it through).

**Pixels.** The TIFF carries the display's ICC profile (the built-in display's is a Display P3 profile). sharp converts to sRGB by default, which made the result differ from `node-screenshots` (mean absolute difference 4.2 on 0-255, B up to 20 off on saturated orange). The decode therefore uses `ignoreIcc: true`, which keeps the stored values: mean absolute difference to `node-screenshots` 0.12 on the same screen (a sample of 1 pixel in 7919; the two captures were taken a few hundred ms apart on a live screen), and 4 ms faster per frame (6 ms vs 10 ms). Colour handling is the same as before; whether the stored values should be treated as sRGB or P3 was not examined.

**Measured with `shared/tools/remote-view-probe.mjs`** (sandboxed host, view-only events, 20 s stream, nothing moved by me). The first 3 screencapture runs are the first design (TIFF written to the SSD) on an idle desktop; the last 2 are the final design (RAM disk) and ran while something on the screen was changing (8.4-8.75 changed frames/s), so frame rate and bytes are not comparable between those groups:

| | node-screenshots (`VIBE9_MAC_CAPTURE=nodescreenshots`, 100 s window, idle) | screencapture, TIFF on SSD (3 runs, 20 s, idle) | screencapture, RAM disk (2 runs, 20 s, screen changing) |
|---|---|---|---|
| first `screen-dimensions` | 30046 ms | 218 / 205 / 167 ms | 272 / 265 ms (includes creating the RAM disk) |
| first `tiles-bin-v2` after `start-streaming` | 60094 ms | 366 / 369 / 368 ms | 258 / 284 ms |
| first frame | 117 tiles, 561 KB | 117 tiles, 580 KB | 117 tiles |
| frames with changes | 2 in 100 s (0.02/s) | 2 / 7 / 7 in 20 s (0.1 / 0.35 / 0.35 per s) | 175 / 168 in 20 s (8.75 / 8.4 per s) |
| tiles per later frame | 2 | 1 (max 1-4) | 6.5 / 6.3 (4-8) |
| bytes/s over the window | 5.8 KB/s | 30-34 KB/s (almost all the first frame) | 358 / 337 KB/s |
| host CPU (ps cputime deltas, 2 s samples) | avg 11% (max 21%) | avg 26 / 26 / 27% (max 43-52%) | avg 40 / 38% (max 46 / 45%) |
| host RSS | up to 360 MB | up to 275 MB | up to 278 MB |
| whole-machine CPU while streaming | 78% idle | 78-82% idle | 77-79% idle |
| disk traffic | not measured | about 5 GB for one 22 s stream (active screen, measured once) | about 140 MB for two streams |

"Frames" counts only frames that had changed tiles: an idle desktop sends the first full frame and then about one tile every few seconds, so the dirty-tile logic still works; with changes on the screen the host sent 8-9 frames per second (the probe cannot see how often the host captures, only what it sends). The CPU of the old path is low only because it sat idle for 30 s per frame.

**Not verified.**
- Other macOS versions (the 30 s may be specific to macOS 26), Intel Macs, Windows and Linux (unchanged code path; the darwin branch is the only new one).
- More than one display with a non-primary monitor. Earlier in the session, with the external 4K attached, `captureFull(monitor)` returned 3456x2234 for the built-in and 3840x2160 for the external, matching `Monitor.all()` (and `-D 1`, `-D 2` gave the same sizes), but only sizes were compared: pixel-level proof that `-D 2` shows the same screen as the second `Monitor` was not obtained (the screen was changing between captures). The external was disconnected before the RAM disk version was run, so the final code was only exercised on one display. Two displays with the same pixel size are never mapped (they stay on the slow path). Mirrored displays, a display ordering that differs from `screencapture`'s, and hot-plugging were not tested.
- Screen Recording denied: not tested (it would need changing system settings). From general knowledge `screencapture` then returns the desktop without other apps' windows rather than an error, so no failure is raised and the image is not obviously blank; the code has no signal to detect that and does not try.
- The RAM disk on other setups: a Mac that restricts `hdiutil`/`mount` for non-admin users or an MDM policy (then the PNG-on-disk path is used, untested for a real run), Spotlight or Time Machine touching the volume (`nobrowse` is set; not observed either way), a very large display (a 6K frame is about 80 MB; two of them fit the 256 MB disk, more would fail the capture and count toward the failure limit). Detaching a RAM disk left by a killed host (`sweepStale`) is covered by a stub test only, never against a really killed host.
- The host's CPU load on a busy screen beyond a changing area of the desktop, the phone-side experience over the relay, and a locked screen / display asleep.
