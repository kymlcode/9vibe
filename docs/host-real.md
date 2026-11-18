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
- Runs `/usr/sbin/screencapture -x -r -t tiff -D <n> <file>` through `execFile` with an argument array (no shell; nothing from the client is part of the command; `-C` is not passed so the cursor is not captured; `-x` no sound). The child is spawned under `umask 077` (restored right after the spawn).
- **Not a pipe.** `screencapture` cannot write to a pipe on this macOS (`-`, `/dev/stdout` and `/dev/fd/1` all fail with "cannot write file to intended destination"; `-` creates a file named `-`), so the frame has to be a file.
- Format (3456x2234, this Mac, capture + read + decode to raw RGBA with sharp, 4 runs each): TIFF 100-113 ms total (capture ~95, decode ~10); JPG 116-124 ms (lossy, not chosen: it is no faster and loses text sharpness); PNG 395-413 ms; BMP is not readable by sharp. The decode keeps the stored pixel values (`ignoreIcc`; see "Pixels").
- Display: `-D 1` is the main display. The monitor is looked up by identity (name, size, position, scale, as `MonitorManager` does) in a FRESH `Monitor.all()` on every capture, so a stale `isPrimary()` on a pinned handle does not matter. The primary maps to 1. A non-primary display maps to 2 plus its position among the non-primary displays, only when no other display has the same pixel size (the same rule refuses a primary-sized twin). After the capture the image size must equal `width*scaleFactor x height*scaleFactor` of the monitor (what `TileManager` computes), checked by every caller; a mismatch leaves that display on `node-screenshots` for 60 s and then tries again. Screen size, tile size and tile count in `screen-dimensions` are identical to the old path (3456x2234, tile 278, 117 tiles, the same numbers in every probe run).
- Robustness: 5 s timeout, SIGKILL on timeout (and a 1 s grace so an unkillable child cannot hang the call); one `screencapture` per display at a time (callers arriving meanwhile share one follow-up run); on failure, timeout, empty or inconsistent image, or a throwing monitor lookup, the same call falls back once to `node-screenshots`, and callers arriving during that 30 s fallback share it instead of starting more. Failures are counted per display: after 3 in a row that display is not tried for 30 s, then once more; the pause doubles up to 5 min and a success clears it. Logs carry error codes only, never a path. While the host is stopping, a failed capture does not start a `node-screenshots` fallback (it would hold `process.exit` for up to 30 s: measured, see "Stop methods").
- Switches: `VIBE9_MAC_CAPTURE=nodescreenshots` forces the old path (an unknown value is logged once and the default is kept); `VIBE9_MAC_RAMDISK=0` keeps `screencapture` but writes PNG through a private temp directory on the real disk. Settings are in `REMOTE_CONFIG.pipeline.macCaptureBackend` / `macCapture`; the sandbox passes both variables through.

### The RAM disk: what exists, for how long, who can read it

- **Why.** An uncompressed 3456x2234 TIFF is 31 MB. Written to the SSD it measured 29.7 MB of disk traffic per capture (`iostat`, 20 captures: 594 MB; PNG 4.3 MB per capture, JPG 1.2 MB), about 5 GB in one 22 s stream of an active screen. A RAM disk keeps the pixels off the SSD.
- **Cost.** 256 MB of RAM is set aside (`ram://524288`) while the disk exists; the host process's RSS does not show it. The host's own RSS was 235-278 MB during streaming (the old path's 360 MB is not comparable: that path was idle for 30 s per frame, and the number leaves out this 256 MB).
- **Lifetime.** Created on the first capture (`hdiutil attach -nomount ram://...`, `newfs_hfs`, `mount -t hfs -o nobrowse,noatime` on a `mkdtemp` directory `<tmp>/vibe9-ram-<pid>-<random>`, no root needed, hidden from Finder). Detached (unmount, then plain `hdiutil detach`; `-force` only when the plain one fails) 15 s after the last capture finished, so when the phone view is closed nothing is mounted. It is created again on demand. A setup that takes more than 10 s is abandoned (the capture goes through the disk as PNG) and cleans up after itself when it finally returns; a failed setup is not retried for 60 s.
- **At quit.** The host's own SIGINT/SIGTERM/exit handlers cannot be relied on: `shutdownAll` in `host/cli/core/lifecycle.js` sends SIGTERM to the server and, in the same synchronous run, `lsof ... | xargs kill -9` on port 2308, and the server waits 500 ms or more before it exits, so the server can be SIGKILLed before its handlers run (the review's reading of the code; in my replays it never was, see the table). So the store registers its own handlers FIRST (`prependListener`) for SIGTERM, SIGINT and SIGHUP and tears the disk down synchronously before the host's own shutdown starts, then leaves the signal to the host's handler (or raises it again if nobody else listens). Whether that wins the race is measured under "Stop methods".
- **After a kill -9** (or a SIGKILL that wins the race) the disk stays mounted: nothing can run. A state file `<tmp>/vibe9-ram-<pid>-<random>.dev` (mode 0600, written right after the attach, holds only the device name) lets the next host find it. The sweep runs when the remote feature module loads at host start (one `hdiutil info` when there is a state file, nothing otherwise) and again on the first capture. It detaches only a device that `hdiutil info -plist` (parsed through `plutil -convert json`) shows as a `ram://` image owned by this user and mounted at exactly the recorded mount point inside this host's temp dir, whose recorded pid is dead (EPERM counts as alive). Anything it cannot prove stays where it is, with one log line per kind of failure (codes only). It also removes an orphan mount directory (a kill between `mkdtemp` and the attach) with `rmdir`, which never deletes content.
- **Who can read the frames.** The frames are pixels of the whole screen. For a few tens of milliseconds per capture they exist as files on the RAM disk, then they are deleted right after the decode. Measured in a sandboxed stream (`shared/tools/remote-frame-stat.mjs`): the mount point is `drwx------`, owner = the host's user, and the volume is mounted with ownership enforced (no `noowners`; mount line `hfs, local, nodev, nosuid, noatime, nobrowse`); the frame files (the final one and the hidden temp file `screencapture` makes first) are `-rw-------`, owner = the host's user; the state file and the Spotlight marker `.metadata_never_index` are `-rw-------`. Without the `umask 077` the frame files were `-rw-r--r--` (measured), still inside the 0700 directory. So another local user cannot read them; root can; **any process running as the same user can**, for those milliseconds, and for as long as a disk is left behind after a kill. Before this change the pixels never touched a file. That other users cannot open the volume was concluded from these modes and the mount flags, not tried with a second account. Time Machine and Spotlight are kept out by `nobrowse` and the marker file; not observed either way.
- **If the RAM disk is unavailable** (policy, failed setup, ejected behind our back): one log line, and frames go through a fresh private `mkdtemp` directory (0700) on the real disk as PNG, removed after every capture, with a 60 s window before the RAM disk is tried again. If someone ejects the volume, the host notices (the mount point's st_dev equals its parent's) before writing and stops writing into the leftover directory.

### Stop methods (measured 2026-11-19, sandbox, `shared/tools/remote-stop-matrix.mjs`)

The CLI cannot be started in a sandbox (port 2308 is fixed and its shutdown kills whatever listens there), so each case starts `node host/index.js` (the server child the CLI spawns) in a temp HOME on port 2399, streams view-only with the probe, and stops it the way a user does:
- `sigint`: Ctrl+C (SIGINT to the process group);
- `sigterm+kill9`: the CLI's `shutdownAll` (SIGINT/SIGTERM/SIGHUP to the CLI, tray or UI quit): SIGTERM to the server and, in the same synchronous run, the exact `lsof ... | xargs kill -9` line of `killProcessOnPort`;
- `sigterm`: `kill <pid>`, which is also what `host-real.sh stop` sends first;
- `kill9`: `kill -9 <pid>`.

"stream active" = the probe was streaming, the RAM disk mounted with frames passing through it; "stopped 22 s earlier" = the probe ended and 22 s passed (the disk detaches after 15 s).

| stop method | stream | host gone after | RAM disk still mounted | state file left | frame files left | after the NEXT host start |
|---|---|---|---|---|---|---|
| sigint | active | 654 ms | no | no | no | nothing to sweep |
| sigint | stopped 22 s earlier | 569 ms | no | no | no | nothing to sweep |
| sigterm+kill9 | active | 586 ms | no | no | no | nothing to sweep |
| sigterm+kill9 | stopped 22 s earlier | 527 ms | no | no | no | nothing to sweep |
| sigterm | active | 655 ms | no | no | no | nothing to sweep |
| sigterm | stopped 22 s earlier | 565 ms | no | no | no | nothing to sweep |
| **kill9** | **active** | 107 ms | **yes** | **yes** | **yes (3)** | **removed: 0 mounted, 0 state files, 0 frames** |
| kill9 | stopped 22 s earlier | 123 ms | no | no | no | nothing to sweep |

A different problem showed up first, and was fixed: with the store's teardown running in the signal handler, 5 of 10 active-stream stops (2 of 5 `sigterm+kill9`, 3 of 5 `sigint`) did not exit within 20 s (state `Ss`, no leftovers). The host sat in `process.exit` waiting for a 30 s `node-screenshots` job that a capture failing under the vanishing disk had started as its fallback (`sample` of the hung process: main thread in `uv_thread_join`, a `libuv-worker` inside `node-screenshots`). In none of the replays did the `kill -9` land before the teardown, so the race against it that the review predicted was not observed; why (the server closes its listening socket first, so `lsof` may find nothing to kill) was not checked. After the "no fallback while stopping" rule: 12 further active-stream stops (6 `sigterm+kill9`, 6 `sigint`) all exited in 553-672 ms and left nothing mounted, no state file and no frame file. Timing can still differ on a loaded machine: a SIGKILL that arrives before the synchronous teardown has finished (its duration was not measured) leaves the disk, and the next host start removes it, exactly as in the `kill9` row.


**Pixels.** The TIFF carries the display's ICC profile (the built-in display's is a Display P3 profile). sharp converts to sRGB by default, which made the result differ from `node-screenshots` (mean absolute difference 4.2 on 0-255, B up to 20 off on saturated orange). The decode therefore uses `ignoreIcc: true`, which keeps the stored values: mean absolute difference to `node-screenshots` 0.12 on the same screen (a sample of 1 pixel in 7919; the two captures were taken a few hundred ms apart on a live screen), and 4 ms faster per frame (6 ms vs 10 ms). Colour handling is the same as before; whether the stored values should be treated as sRGB or P3 was not examined. `raw({ depth: "uchar" })` is also set; on sharp 0.33.5 a 16-bit TIFF already comes out as 8-bit without it (a test pins the output), so that option is a guard, not a fix.

**Measured with `shared/tools/remote-view-probe.mjs`** (sandboxed host, view-only events, 20 s stream, nothing moved by me). Column 2 is the first design (TIFF written to the SSD), on an idle desktop; columns 3 and 4 had something on the screen changing (8-9 changed frames/s), so frame rate and bytes are not comparable with the idle columns. Column 4 is the final code (RAM disk with idle detach, per-display cool-down, umask, fresh monitor list on every capture).

| | node-screenshots (`VIBE9_MAC_CAPTURE=nodescreenshots`, 100 s window, idle) | screencapture, TIFF on SSD (3 runs, idle) | screencapture, RAM disk, first version (2 runs) | screencapture, final code (3 runs) |
|---|---|---|---|---|
| first `screen-dimensions` | 30046 ms | 218 / 205 / 167 ms | 272 / 265 ms | 289 / 253 / 281 ms (includes creating the RAM disk) |
| first `tiles-bin-v2` after `start-streaming` | 60094 ms | 366 / 369 / 368 ms | 258 / 284 ms | 257 / 296 / 291 ms |
| frames with changes | 2 in 100 s (0.02/s) | 2 / 7 / 7 in 20 s | 175 / 168 in 20 s (8.75 / 8.4/s) | 173 / 165 / 166 in 20 s (8.65 / 8.25 / 8.3/s) |
| tiles per later frame | 2 | 1 (max 1-4) | 6.5 / 6.3 | 3.6 / 3.6 / 3.6 (2-6) |
| bytes/s over the window | 5.8 KB/s | 30-34 KB/s (mostly the first frame) | 358 / 337 KB/s | 132 / 128 / 127 KB/s |
| host CPU (ps cputime deltas, 2 s samples) | avg 11% (max 21%) | avg 26-27% (max 43-52%) | avg 40 / 38% (max 46 / 45%) | avg 35.1 / 35.1 / 35.6% (max 44 / 41 / 42%) |
| host RSS (without the 256 MB RAM disk) | up to 360 MB | up to 275 MB | up to 278 MB | 273-274 MB |
| whole-machine CPU while streaming | 78% idle | 78-82% idle | 77-79% idle | 76-81% idle |
| disk traffic | not measured | about 5 GB for one 22 s stream | about 140 MB for two streams | not measured again |

The screen content differed between runs (a moving area of the desktop), so the bytes and tile counts of columns 3 and 4 are not a like-for-like comparison; what the last column shows is that the fixes did not slow streaming down (first tile 257-296 ms, 8.3-8.65 changed frames/s, host CPU 35%). "Frames" counts only frames that had changed tiles: an idle desktop sends the full first frame and then about one tile every few seconds, so the dirty-tile logic still works. The old path's low CPU is only because it sat idle for 30 s per frame.

**Not verified.**
- Other macOS versions (the 30 s may be specific to macOS 26), Intel Macs, Windows and Linux (unchanged code path; the darwin branch is the only new one).
- The shipped CLI start path itself. `host/cli/index.js start` always uses port 2308, `shutdownAll` runs `lsof ... kill -9` on that port, and a real host listens there on the development machine, so it was not started. The stop methods were replayed on a sandbox port against `node host/index.js` (what the CLI spawns), with the exact `lsof | xargs kill -9` line of `killProcessOnPort`. The CLI has no separate `stop` command (only `host-real.sh stop`: SIGTERM, then SIGKILL after 10 s, i.e. the "sigterm" row), and a tray or UI quit goes through the same `shutdownAll` (the "sigterm+kill9" row). Not run: closing the terminal window (SIGHUP to the CLI), a tray quit, a macOS shutdown or logout, a crash of the host.
- More than one display with a non-primary monitor. Earlier in the session, with the external 4K attached, `captureFull(monitor)` returned 3456x2234 for the built-in and 3840x2160 for the external, matching `Monitor.all()` (and `-D 1`, `-D 2` gave the same sizes), but only sizes were compared: pixel-level proof that `-D 2` shows the same screen as the second `Monitor` was not obtained. The external was disconnected before the final code ran, so the final code only ran on one display. How `isPrimary()` behaves on a pinned `Monitor` handle after a real change of the main display was not tested; the code does not depend on it (the fresh list decides) and a unit test pins that. Mirrored displays and hot-plugging were not tested.
- Screen Recording denied: not tested (it would need changing system settings). From general knowledge `screencapture` then returns the desktop without other apps' windows rather than an error, so no failure is raised and the image is not obviously blank; the code has no signal to detect that and does not try.
- The RAM disk on other setups: a Mac that restricts `hdiutil`/`mount` for non-admin users or an MDM policy (the PNG-on-disk path is covered by a stub test, never run for real), a very large display (a 6K frame is about 80 MB; two fit the 256 MB disk, a bigger one would fail the capture and count toward the per-display failure limit), a real second user trying to read the volume, and the memory pressure of the 256 MB on a Mac with little free RAM.
- The host's CPU load on a busy screen beyond a changing area of the desktop, the phone-side experience over the relay, and a locked screen / display asleep.
